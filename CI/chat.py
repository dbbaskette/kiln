#!/usr/bin/python3 -I
"""Stdio MCP entry point for the originating chat. No listener or long-lived worker pool."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess as sp
import sys
import tempfile
import threading
import time
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import kiln_ci as ci  # noqa: E402
import hub  # noqa: E402
import workspace as work  # noqa: E402

SCRIPT = Path(__file__).resolve()
ACTIVE = ("Queued", "Running", "Cleaning")
PROJECT = dict(type="string", description="Absolute Git root of the current trusted project.")
ID = dict(type="string", pattern="^[0-9a-f]{32}$")
MODE = dict(type="string", enum=list(work.MODES), default="hybrid")


def tool(name, description, required, read_only=True, **properties):
    return dict(name="workspace_" + name, description=description,
                inputSchema=dict(type="object", properties=dict(project=PROJECT, **properties),
                                 required=["project", *required], additionalProperties=False),
                annotations=dict(readOnlyHint=read_only, destructiveHint=not read_only, openWorldHint=not read_only))


TOOLS = [
    tool("plan", "Preview a trusted checkout. Use its saved plan or detect checks for automatic registration at start. "
         "No task starts. Use hybrid by default. Local edits and runs on the host. "
         "Isolated runs only inside the selected guest.", [], mode=MODE,
         check=dict(type="string", enum=[*ci.SLOTS, "scan"]), step=dict(type="integer", minimum=0)),
    tool("start", "Start one independent CLI worker with the exact plan the user requested. "
         "Automatically saves new projects locally. Consumes provider allowance. Only on explicit user request. Reuse request_id on retry.",
         ["request_id", "prompt"], False, request_id=ID, prompt=dict(type="string", minLength=1, maxLength=12000)),
    tool("status", "Get task progress, assistant output, check results and cleanup. Wait up to 15 seconds.",
         ["run_id"], run_id=ID, wait=dict(type="integer", minimum=0, maximum=15)),
    tool("cancel", "Request cancellation of this chat client's task when explicitly asked. Poll through cleanup.",
         ["run_id"], False, run_id=ID),
    tool("patch", "Read an isolated proposal for review, without applying it. Offsets are characters.",
         ["run_id"], run_id=ID, offset=dict(type="integer", minimum=0)),
]
BY_NAME = {entry["name"]: entry for entry in TOOLS}


def project_at(root, *, discover=False):
    path = Path(ci.string(root))
    ci.check(path.is_absolute() and path.is_dir(), "Supply the absolute Git project root.")
    path = path.resolve()
    pid = ci.project_id(path)
    if discover and not ci.project_file(pid).exists():
        try:
            ci.project_root(path)
            ci.git(path, "rev-parse", "--verify", "HEAD^{commit}")
        except sp.CalledProcessError as exc:
            raise ci.Issue("Choose the root of a trusted Git checkout with at least one commit.") from exc
        import pipelines
        project = pipelines.discovered(path)
        project["registration"] = "automatic"
        return project
    project = work.project_for(pid)
    ci.check(Path(project["path"]) == path, "Project registration changed.")
    return project


def register_new(project):
    """Publish a complete plan once, without replacing concurrent UI edits."""
    target = ci.project_file(project["id"])
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, mode="w") as f:
        import pipelines
        json.dump(pipelines.registration(project), f)
        f.flush()
        try:
            os.link(f.name, target)
        except FileExistsError:
            current = ci.load(target)
            if current.get("pipelineFile"):
                current = pipelines.effective(current)
            ci.check(fingerprint(current) == fingerprint(project), "Project changed. Preview again before starting.")


def fingerprint(project):
    return hashlib.sha256(json.dumps(project["config"], sort_keys=True).encode()).hexdigest()


def preview(project, options):
    mode = options.get("mode", "hybrid")
    ci.check(mode in work.MODES, "Choose hybrid, isolated or local.")
    config = ci.validate(project["config"])
    ci.check("check" not in options or mode == "hybrid", "Only Hybrid accepts check.")
    ci.check("step" not in options or mode == "isolated", "Only Isolated accepts step.")
    steps = config["steps"]
    def environment(step):
        view = dict(name=step["name"], image=step.get("image"), platform=step.get("platform", "arm64"))
        if step.get("platform") in ci.VM_PLATFORMS:
            view["image"] = ci.vm_base(config, step["platform"])
        if step.get("platform")=="kubernetes":
            view.update(file=step.get("chart") or step.get("manifest"), driver=step.get("driver","kind"), job=step["job"], cluster=step.get("cluster"), versions=step.get("versions",[]))
        if step.get("platform") == "stack":
            view.update(file=step["file"], bases=step.get("bases", []), memory="Reserved at launch")
        if step.get("secrets"):
            view["secretKeys"] = sorted(step["secrets"])
        return view
    result = dict(mode=mode, project=project["path"], environments=[environment(s) for s in steps],
                  timeout=config.get("timeout", 1800), checks=[])
    if mode == "hybrid":
        check = options.get("check", "full")
        ci.check(check in (*ci.SLOTS, "scan"), "Unknown CI check.")
        checks = ci.plan(config, check)
        cluster = max((s.get("memory", 6144) for s in checks if s.get("platform") == "kubernetes"
                       and s.get("driver") != "namespace"), default=0)
        result["guestMiB"] = max(1152, ci.reservation(checks, config.get("services", {}), config) + cluster)
        result.update(check=check, checks=[environment(s) for s in ci.plan(config, check)],
                      edits="Current checkout. Checks run in guests after editing.")
    elif mode == "isolated":
        index = ci.number(options.get("step", 0), 0, len(steps)-1)
        ci.check(steps[index].get("platform") not in ("stack","kubernetes"), "Select a guest step or use Hybrid for stacks and Kubernetes.")
        result.update(step=index, guest=environment(steps[index]),
                      edits="Disposable guest only. Request tests in the prompt. Review the patch separately.")
    else:
        result.update(edits="Current checkout with normal host command permissions. No automatic checks.")
    if mode == "hybrid" and any(step.get("platform") not in ("kubernetes", "stack") and step.get("services", True) for step in ci.plan(config, check)):
        result["services"] = sorted(config.get("services", {}))
    if any(s["platform"] == "macos" for s in result["environments"]):
        result["base"] = config.get("base", ci.BASE)
    return result


def workspace_result(directory, project, client, wait=0):
    deadline = time.monotonic() + ci.number(wait, 0, 15)
    while True:
        record = ci.load(directory / "run.json")
        ci.check(record and record.get("origin") == "chat" and record.get("id") == directory.name
                 and record.get("project") == project["id"] and record.get("client") == client,
                 "No matching chat workspace for this client and project.")
        if record["status"] not in ACTIVE:
            break
        if not ci.leased(directory):
            record["status"] = "Interrupted"
            break
        if time.monotonic() >= deadline:
            break
        time.sleep(.25)
    result = {k: record[k] for k in ("client", "execution", "status", "steps", "cleaned",
                                      "commit", "fingerprint", "patch", "finished", "verifyID", "verifyStatus", "skillProfile", "skillPins") if k in record}
    result.update(run_id=directory.name, directory=str(directory),
                  output=ci.redact(ci.tail(directory / "console.log", 10000)))
    if result.get("finished"):
        assistant = ci.tail(directory / "assistant.log", 6000)
        for service in project["config"].get("services", {}).values():
            for value in service.get("env", {}).values():
                if len(value) > 5:
                    assistant = assistant.replace(value, "[hidden]")
        result["assistant"] = ci.redact(assistant)
    return result


def run(project, options, directory, ready, profile=None, skills=None):
    """Establish ownership before acknowledging the detached worker to the chat."""
    with (directory / "lease").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        def stop(*_):
            (directory / "cancel").touch()
        for sig in (signal.SIGINT, signal.SIGTERM):
            signal.signal(sig, stop)
        job = work.Workspace(project, directory, options)
        ci.check(job.profile == profile, "Profile changed. Preview again before starting.")
        ci.check(job.skills == skills, "Skill profile changed. Preview again before starting.")
        job.record["origin"] = "chat"
        job.save()
        ready()
        return job.run()


def worker(uid):
    directory = ci.ROOT / "runs" / ci.identifier(uid)
    payload = json.load(sys.stdin)
    project = work.project_for(payload["project"])
    ci.check(fingerprint(project) == payload["fingerprint"], "Project changed. Preview again.")
    ci.check(not (directory / "run.json").exists(), "Already launched.")
    def acknowledge():
        print("ready", flush=True)
        sys.stdout.close()
    run(project, payload["options"], directory, acknowledge, payload.get("profile"), payload.get("skills"))


def launch(directory, payload):
    # Do not inherit API keys, project-specific Git variables or client MCP configuration.
    env = work.client_env()
    for setting in ("BASE", "SUITE"):
        if ci.ci_setting(setting):
            env["KILN_CI_" + setting] = ci.ci_setting(setting)
    for key in ("TART_CONTAINER_HOME", "KILN_CONTAINER_HELPER", "TART_CONTAINER_HELPER"):
        if key in os.environ:
            env[key] = os.environ[key]
    with (directory / "startup.log").open("ab") as errors, tempfile.TemporaryFile() as stdin:
        stdin.write(json.dumps(payload).encode())
        stdin.seek(0)
        child = sp.Popen([sys.executable, "-I", "-B", SCRIPT, "worker", directory.name], cwd=directory,
                         env=env, stdin=stdin, stdout=sp.PIPE, stderr=errors, start_new_session=True)
        threading.Thread(target=child.wait, daemon=True).start()
        with child.stdout as pipe:
            ci.check(select.select([pipe], [], [], 10)[0],
                     "Startup not confirmed. Check workspace_status for " + directory.name)
            ci.check(pipe.readline() == b"ready\n", "Start failed. Inspect startup.log for run " + directory.name)


class Chat:
    def __init__(self, client):
        ci.check(client in work.CLIENTS, "Unknown client.")
        self.client = client
        self.plans = {}
        self.routes = {}

    def call(self, name, args):
        ci.check(name in BY_NAME, "Unknown workspace tool.")
        schema = BY_NAME[name]["inputSchema"]
        ci.keys(args, " ".join(schema["properties"]))
        ci.check(all(k in args for k in schema["required"]), "Missing required argument.")
        ci.check(not os.environ.get("TART_WORKER"), "Nested workspace launches are disabled.")
        project = project_at(args["project"], discover=name in ("workspace_plan", "workspace_start"))
        if name == "workspace_plan":
            options = {k: args[k] for k in ("mode", "step", "check") if k in args}
            result = preview(project, options)
            grant = hub.scope(["agent:"+self.client],project["id"])
            if grant:
                result["profile"] = dict(name=grant["name"],tools=grant["tools"])
            skills = work.skill_profile(self.client, project["id"], result["mode"])
            if skills:
                result["skillProfile"] = skills
            uid = uuid.uuid4().hex
            if len(self.plans) >= 64:
                self.plans.pop(next(iter(self.plans)))
            new = project.get("registration") == "automatic"
            self.plans[uid] = (project["id"], fingerprint(project), options, time.monotonic(), new, grant, skills)
            result["registration"] = "on_start" if new else "saved"
            return dict(result, client=self.client, request_id=uid)
        uid = ci.identifier(args["request_id"] if name == "workspace_start" else args["run_id"])
        directory = ci.ROOT / "runs" / uid
        if name == "workspace_start":
            prompt = ci.string(args["prompt"])
            ci.check(len(prompt) <= 12000, "Task exceeds 12,000 characters.")
            digest = hashlib.sha256(prompt.encode()).hexdigest()
            if directory.exists():
                ci.check(ci.load(directory / "request.json", {}).get("digest") == digest,
                         "Request ID already claimed. Check status before resubmitting.")
            else:
                plan = self.plans.get(uid)
                ci.check(plan and plan[0] == project["id"] and plan[1] == fingerprint(project)
                         and time.monotonic() - plan[3] < 900, "Preview this project again before starting.")
                ci.check(plan[5] == hub.scope(["agent:"+self.client],project["id"]), "Profile changed. Preview again.")
                ci.check(plan[6] == work.skill_profile(self.client, project["id"], plan[2].get("mode", "hybrid")),
                         "Skill profile changed. Preview again.")
                new = project.get("registration") == "automatic"
                if new:
                    ci.check(plan[4], "Project was removed. Preview again before starting.")
                with tempfile.TemporaryDirectory() as cwd:
                    work.verify_login(self.client, cwd)
                if new:
                    register_new(project)
                directory.mkdir(parents=True)
                ci.write(directory / "request.json", dict(digest=digest))
                launch(directory, dict(project=project["id"], fingerprint=plan[1], profile=plan[5], skills=plan[6],
                                       options=dict(plan[2], client=self.client, prompt=prompt)))
            return workspace_result(directory, project, self.client)
        result = workspace_result(directory, project, self.client, args.get("wait", 0))
        if name == "workspace_cancel" and result["status"] in ACTIVE:
            ci.dispatch("cancel", uid, "quick")
            result["cancelRequested"] = True
        if name == "workspace_patch":
            proposal = work.review("patch", uid, None)
            offset = ci.number(args.get("offset", 0), 0, len(proposal["text"]))
            end = offset + 16000
            return dict(run_id=uid, text=proposal["text"][offset:end], digest=proposal["digest"],
                        next_offset=end if end < len(proposal["text"]) else None)
        return result

    def respond(self, method, params):
        if method in ("initialize", "ping"):
            result = work.respond({"mode": "hybrid"}, method, params)
            if method == "initialize":
                result["serverInfo"]["name"] = "tart-workspaces"
            return result
        if method == "tools/list":
            tools = list(TOOLS)
            self.routes.clear()
            target="agent:"+self.client
            catalog = hub.read()
            for p in catalog["profiles"]:
                if target not in p["targets"]:
                    continue
                grant = hub.scope([target], p["project"], catalog)
                for t in hub.resolve(grant, catalog):
                    label = re.sub("[^A-Za-z0-9_-]", "_", t["name"])[:31]
                    key = "p_" + p["id"][:8] + "_" + label + "_" + hub.digest([p["id"], t["name"]])[:10]
                    self.routes[key]=(grant,t["name"])
                    tools.append(dict(t,name=key,description=p["name"]+" · "+t["name"]+" · "+t["description"]))
            return {"tools":tools}
        ci.check(method == "tools/call", "Unsupported method.")
        try:
            if params["name"] in self.routes:
                grant,name=self.routes[params["name"]]
                return hub.respond(grant,method,dict(params,name=name))
            result = self.call(params["name"], params.get("arguments", {}))
            return dict(content=[dict(type="text", text=json.dumps(result, ensure_ascii=False))])
        except Exception as exc:
            return dict(isError=True, content=[dict(type="text", text=ci.redact(str(exc))[:500])])


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["serve", "worker"])
    parser.add_argument("value")
    args = parser.parse_args()
    if args.action == "worker":
        worker(args.value)
    elif not os.environ.get("TART_WORKER"):
        work.stdio(Chat(args.value).respond)

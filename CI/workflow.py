"""Only explicit invocation flags can test, deploy or export a Stack draft."""

import json
from pathlib import Path
import os
import signal

import kiln_ci as ci
import infra
import cluster


def preview(args, options):
    check = args.test
    dest = args.stack_out
    target = args.cluster
    ci.check(not (target and dest), "Choose one deployment destination.")
    if not (target or dest or check):
        return {}
    ci.check(
        not (target or dest) or not options.push,
        "Choose local deployment or publishing.",
    )
    if target or dest:
        cluster.namespace(args.workload)
        ci.number(args.port, 1, 65535)
    result = {}
    if target:
        r = infra.read(target)
        ci.check(
            not r.get("run")
            and r["driver"] != "docker"
            and r["phase"] == "ready"
            and infra.info(r)["Running"],
            "Start a Kubernetes cluster first.",
        )
        ci.check(
            options.arch != "amd64" or r["intel"],
            "Choose a cluster with Intel apps enabled.",
        )
        cluster.namespace(args.namespace)
        ci.check(
            args.dry_run or args.yes, "Use --yes to confirm this local deployment."
        )
        result.update(
            cluster=target,
            machineID=r["id"],
            namespace=args.namespace,
            workload=args.workload,
            port=args.port,
        )
    if dest:
        ci.check(
            dest.endswith((".yaml", ".yml"))
            and Path(dest).name == dest
            and len(dest) < 128,
            "Use a new YAML filename in the trusted checkout.",
        )
        import re

        ci.check(
            re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.ya?ml", dest)
            and not os.path.lexists(Path(options.path) / dest),
            "Select an unused Compose filename.",
        )
        result.update(stack=dest, workload=args.workload, port=args.port)
    if check:
        import automation

        p = automation.project(options.path, check)
        result["checks"] = ci.preview(p, check)
        result["plan"] = automation.plan_digest(p, check)
        result["mode"] = check
    return result


def run(args, options):
    import builder

    plan = preview(args, options)
    if args.dry_run:
        return dict(builder.dispatch(options), workflow=plan)
    if args.test:
        import automation

        p = automation.project(options.path, args.test)
        ci.check(
            plan["plan"] == automation.plan_digest(p, args.test), "Test plan changed."
        )
        handlers = {s: signal.getsignal(s) for s in (signal.SIGINT, signal.SIGTERM)}
        try:
            record = ci.run_project(
                p, p["id"], args.test, plan_digest=plan["plan"], build_gate=True
            )
        finally:
            for s, h in handlers.items():
                signal.signal(s, h)
        ci.check(
            record["status"] == "Passed" and record["cleaned"],
            "Tests did not pass. Check run " + record["id"],
        )
        plan["testRun"] = record["id"]
        options.testedSource = record["buildSource"]
    result = builder.dispatch(options)
    if not plan or result["status"] != "Passed" or not result["cleaned"]:
        return result
    result["workflow"] = plan
    if (args.cluster or args.stack_out) and result.get("imageFindings", 0) > 0:
        plan["blocked"] = (
            "The image was built. Review Trivy findings before deployment."
        )
        result["error"] = plan["blocked"]
        return result
    if args.cluster:
        with infra.lock("machine-" + args.cluster):
            r = infra.read(args.cluster)
            ci.check(r["id"] == plan["machineID"], "Cluster changed during this build.")
            args.image = result["image"]
            args.arch = result["architecture"]
            plan["deployment"] = cluster.execute("deploy", r, args)
    if args.stack_out:
        service = dict(
            image=result["image"],
            ports=[str(args.port)],
            platform="linux/" + result["architecture"],
        )
        with (Path(options.path) / args.stack_out).open("x") as out:
            json.dump(dict(services={args.workload: service}), out, indent=2)
            out.write("\n")
    return result

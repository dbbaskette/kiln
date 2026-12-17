"""CI manifests only cross through a read-only share. No admin credentials for checks."""

import contextlib
import json
import shutil
import tempfile
import time
import uuid

import kiln_ci as ci
import cluster
import infra


def validate(step):
    ci.keys(
        step, "name platform when driver versions memory manifest chart job cluster"
    )
    ci.string(step.get("name"))
    ci.check(step.get("when", "quick") in ci.SLOTS, "Choose quick, full or release.")
    ci.check(
        ("manifest" in step) != ("chart" in step),
        "Provide one local manifest or Helm chart.",
    )
    ci.relative(step["manifest"] if "manifest" in step else step["chart"])
    cluster.namespace(ci.string(step.get("job")))
    ci.number(step.get("memory", 6144), 4096, 16384)
    driver = step.get("driver", "kind")
    ci.check(
        driver in ("k3s", "kind", "namespace"), "Use kind, k3s or a trusted namespace."
    )
    if driver == "namespace":
        infra.label(step.get("cluster"))
        ci.check(
            "versions" not in step and "memory" not in step,
            "A shared cluster has a fixed version and budget.",
        )
    else:
        ci.check("cluster" not in step, "Use namespace mode for a named cluster.")
        versions = step.get("versions", [infra.VERSIONS[0]])
        ci.check(
            isinstance(versions, list)
            and 1 <= len(versions) <= len(infra.VERSIONS)
            and all(v in infra.VERSIONS for v in versions)
            and len(set(versions)) == len(versions),
            "Choose supported, distinct Kubernetes versions.",
        )


def permissions(r, ns, owner, shared):
    metadata = dict(
        name=ns,
        labels={
            "kiln.dev/owner": owner,
            "pod-security.kubernetes.io/enforce": "restricted"
            if shared
            else "baseline",
        },
    )
    cluster.kube(
        r,
        "create",
        "-f",
        "-",
        data=json.dumps(
            dict(kind="Namespace", apiVersion="v1", metadata=metadata)
        ).encode(),
    )
    api = "rbac.authorization.k8s.io"
    sa = dict(name="check", namespace=ns)
    resources = [
        dict(
            apiVersion="v1",
            kind="ServiceAccount",
            metadata=sa,
            automountServiceAccountToken=False,
        ),
        dict(
            apiVersion=api + "/v1",
            kind="Role",
            metadata=sa,
            rules=[
                dict(
                    apiGroups=["", "apps", "batch"],
                    resources=["services", "deployments", "jobs", "configmaps"],
                    verbs=["get", "list", "watch", "create", "update", "patch"],
                ),
                dict(
                    apiGroups=[""],
                    resources=["pods", "pods/log", "events"],
                    verbs=["get", "list", "watch"],
                ),
            ],
        ),
        dict(
            apiVersion=api + "/v1",
            kind="RoleBinding",
            metadata=sa,
            subjects=[dict(kind="ServiceAccount", **sa)],
            roleRef=dict(apiGroup=api, kind="Role", name="check"),
        ),
        dict(
            apiVersion="v1",
            kind="ResourceQuota",
            metadata=sa,
            spec=dict(
                hard={
                    "pods": "12",
                    "services.nodeports": "0",
                    "services.loadbalancers": "0",
                    "count/jobs.batch": "8",
                }
            ),
        ),
    ]
    cluster.kube(
        r,
        "create",
        "-f",
        "-",
        data=json.dumps(dict(apiVersion="v1", kind="List", items=resources)).encode(),
    )


def clear_namespace(r, ns, owner):
    out = cluster.kube(r, "get", "ns", ns, "--ignore-not-found", "-o", "json")
    if out:
        ci.check(
            json.loads(out)["metadata"].get("labels", {}).get("kiln.dev/owner")
            == owner,
            "Namespace ownership changed.",
        )
        cluster.kube(r, "delete", "ns", ns, "--wait", "--timeout=90s", timeout=105)


def grant(r, path, remove):
    pid = ci.project_id(ci.project_root(path))
    grants = set(r.get("trustedProjects", []))
    if remove:
        grants.discard(pid)
    else:
        grants.add(pid)
    r["trustedProjects"] = sorted(grants)
    infra.save(r)
    return dict(project=pid, cluster=r["name"], allowed=not remove)


def stage(source, target):
    ci.check(
        source.resolve() == source and source.exists(),
        "Choose a local check file or chart without symlinks.",
    )
    files = [source] if source.is_file() else list(source.rglob("*"))
    ci.check(
        len(files) < 1024
        and all(not f.is_symlink() and (f.is_file() or f.is_dir()) for f in files)
        and sum(f.stat().st_size for f in files) < 16 * 1024**2,
        "Keep the manifest or chart under 16 MiB and remove symlinks.",
    )
    if source.is_dir():
        shutil.copytree(source, target)
    else:
        shutil.copyfile(source, target)


def run_one(job, step, r, version, ns, shared, state, output):
    job.watch()
    if shared:
        ci.check(
            job.record["project"] in r.get("trustedProjects", [])
            and r["driver"] != "docker"
            and infra.info(r)["Running"],
            "Start and explicitly authorize this cluster with kiln infra trust.",
        )
        infra.touch(r)
    else:
        infra.start(r)
    job.watch()
    permissions(r, ns, job.dir.name, shared)
    flags = ["-n", ns, "--as=system:serviceaccount:" + ns + ":check"]
    path = step.get("manifest") or step.get("chart")
    with tempfile.TemporaryDirectory(dir=infra.home(r) / "images") as d:
        from pathlib import Path

        stage(job.source / path, Path(d) / "check")
        dest = "/mnt/kiln-images/images/" + Path(d).name + "/check"
        if "chart" in step:
            rendered = infra.guest(
                r,
                "helm",
                "template",
                "check",
                dest,
                "--namespace",
                ns,
                "--include-crds=false",
            )
            cluster.kube(r, *flags, "create", "-f", "-", data=rendered.encode())
        else:
            cluster.kube(r, *flags, "create", "-f", dest)
    name = "job/" + step["job"]
    while True:
        job.watch()
        status = json.loads(cluster.kube(r, *flags, "get", name, "-o", "json")).get(
            "status", {}
        )
        conditions = [
            c["type"] for c in status.get("conditions", []) if c["status"] == "True"
        ]
        if "Failed" in conditions or "Complete" in conditions:
            ci.check(
                "Complete" in conditions,
                "Kubernetes Job failed. Inspect the step diagnostics.",
            )
            return
        time.sleep(2)


def run(job, step, state, output):
    shared = step.get("driver") == "namespace"
    for version in step.get("versions", [infra.VERSIONS[0]]):
        suffix = uuid.uuid4().hex[:16]
        ns = "kiln-ci-" + suffix
        name = step.get("cluster", ns)
        with infra.lock("machine-" + name):
            r = (
                infra.read(name)
                if shared
                else infra.provision(
                    name,
                    driver=step.get("driver", "kind"),
                    memory=step.get("memory", 6144),
                    version=version,
                    idle=125,
                )
            )
            if shared:
                ci.check(
                    job.record["project"] in r.get("trustedProjects", [])
                    and r["driver"] != "docker"
                    and infra.info(r)["Running"],
                    "Authorize this project in Infrastructure first.",
                )
            else:
                r["run"] = job.dir.name
                infra.save(r)
            job.record["clusterLease"] = dict(
                name=name, id=r["id"], namespace=ns, shared=shared
            )
            state.setdefault("clusters", []).append(
                dict(driver=r["driver"], version=r["version"], namespace=ns)
            )
            job.save()
            job.log(f"Kubernetes {r['version']} · {r['driver']} · {ns}\n")
            try:
                run_one(job, step, r, version, ns, shared, state, output)
            finally:
                try:
                    with contextlib.suppress(Exception):
                        summary = cluster.kube(
                            r, "get", "pods,jobs,events", "-n", ns, timeout=10
                        )
                        (output / (ns + ".txt")).write_text(ci.redact(summary[:64000]))
                        job.log(ci.redact(summary[-1800:]))
                finally:
                    if shared:
                        clear_namespace(r, ns, job.dir.name)
                    else:
                        infra.remove(r)
                    job.record.pop("clusterLease")
                    job.save()


def recover(record):
    lease = record["clusterLease"]
    with infra.lock("machine-" + infra.label(lease["name"])):
        r = infra.read(lease["name"])
        ci.check(lease["id"] == r["id"], "Cluster identity changed.")
        if lease["shared"]:
            clear_namespace(r, cluster.namespace(lease["namespace"]), record["id"])
        else:
            ci.check(
                r.get("run") == record["id"] and r["name"] == lease["namespace"],
                "Cluster belongs to another run.",
            )
            infra.remove(r)
        record.pop("clusterLease")

"""Runtime operations for Kiln's isolated single-node Kubernetes environments."""

import json
from pathlib import Path
import re
import subprocess as sp
import tempfile
import sys

import kiln_ci as ci
import infra

KINDS = (
    "pods",
    "deployments",
    "services",
    "ingresses",
    "persistentvolumeclaims",
    "jobs",
    "events",
    "statefulsets",
    "daemonsets",
    "replicasets",
    "endpointslices.discovery.k8s.io",
)


def resource(s):
    ci.check(
        isinstance(s, str)
        and len(s) <= 253
        and re.fullmatch(r"[a-z0-9][a-z0-9.-]*", s)
        and ".." not in s,
        "Use a Kubernetes resource name.",
    )
    return s


def namespace(s):
    ci.check(
        len(resource(s)) <= 63 and "." not in s and not s.endswith("-"),
        "Use a valid namespace.",
    )
    return s


def kube(r, *args, **kw):
    return infra.guest(r, "kubectl", *args, **kw)


def load_image(r, ref, arch):
    ci.check(
        arch == "arm64" or (arch == "amd64" and r["intel"]),
        "Enable Intel apps for this machine first.",
    )
    ci.check(
        re.fullmatch(
            r"localhost/kiln-build/[a-f0-9]{32}/[a-z0-9][a-z0-9./_-]*:[a-zA-Z0-9_.-]+",
            ref,
        ),
        "Choose a local Kiln build.",
    )
    with tempfile.TemporaryDirectory(dir=infra.home(r) / "images") as staging:
        layout = Path(staging) / "oci"
        digest = sp.check_output(
            [ci.ENGINE, "scan-layout", ref, arch, layout], text=True, timeout=300
        ).strip()
        ci.check(re.fullmatch(r"sha256:[a-f0-9]{64}", digest), "Invalid manifest.")
        index = ci.load(layout / "index.json")
        manifest = index["manifests"][0]
        if manifest["digest"] != digest:
            ci.check(
                re.fullmatch(r"sha256:[a-f0-9]{64}", manifest["digest"]),
                "Invalid index.",
            )
            manifest = ci.load(layout / "blobs" / "sha256" / manifest["digest"][7:])[
                "manifests"
            ][0]
        ci.check(manifest["digest"] == digest, "Unexpected local image.")
        manifest["annotations"] = {
            "org.opencontainers.image.ref.name": ref,
            "io.containerd.image.name": ref,
        }
        index["manifests"] = [manifest]
        ci.write(layout / "index.json", index)
        script = """set -euo pipefail
cd "$1"
if [[ "$2" = k3s ]]; then
  tar cf - oci-layout index.json blobs | sudo -n k3s ctr images import --platform "linux/$3" -
else
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  skopeo --override-arch "$3" copy oci:. "docker-archive:$tmp/app.tar:$4"
  if [[ "$2" = kind ]]; then
    docker exec -i kiln-control-plane ctr -n k8s.io images import --platform "linux/$3" - <"$tmp/app.tar"
  else
    docker load -i "$tmp/app.tar"
  fi
fi"""
        infra.guest(
            r,
            "bash",
            "-c",
            script,
            "kiln",
            "/mnt/kiln-images/images/" + layout.parent.name + "/oci",
            r["driver"],
            arch,
            ref,
            timeout=400,
        )
    return dict(image=ref, architecture=arch, digest=digest)


def route_details(item):
    """Only project routing and readiness fields, never return pod specs or env."""
    spec = item.get("spec", {})
    if item["kind"] == "Service":
        return dict(ports=[
            dict(port=p["port"], target=str(p.get("targetPort", p["port"])),
                 protocol=p.get("protocol", "TCP"), name=p.get("name", ""))
            for p in spec.get("ports", [])
        ], clusterIP=spec.get("clusterIP"), endpoints={})
    if item["kind"] == "Ingress":
        routes = []
        def add(host, path, backend):
            svc = backend.get("service")
            if svc:
                port = svc["port"]
                routes.append(dict(host=host, path=path, service=svc["name"],
                                   port=str(port.get("name") or port.get("number"))))
        add("*", "/", spec.get("defaultBackend", {}))
        for rule in spec.get("rules", []):
            for path in rule.get("http", {}).get("paths", []):
                add(rule.get("host", "*"), path.get("path", "/"), path["backend"])
        return dict(routes=routes)
    if item["kind"] != "Pod":
        return {}
    status = item.get("status", {})
    ready = any(c["type"] == "Ready" and c["status"] == "True"
                for c in status.get("conditions", []))
    containers = []
    for field in ("containers", "initContainers", "ephemeralContainers"):
        states = {c.get("name"): c for c in status.get(field[:-1] + "Statuses", [])}
        for c in spec.get(field, []):
            if not c.get("name"):
                continue
            cs = states.get(c["name"], {})
            state = cs.get("state", {})
            reason = (state.get("waiting") or state.get("terminated") or {}).get("reason")
            containers.append(dict(name=c["name"], image=c.get("image", ""),
                                   ready=bool(cs.get("ready")), restarts=cs.get("restartCount", 0),
                                   state=reason or ("Running" if "running" in state else "Pending")))
    return dict(podReady=ready, members=containers, podIP=status.get("podIP"))


def describe(item):
    meta = item["metadata"]
    kind = item["kind"]
    status = item.get("status", {})
    spec = item.get("spec", {})
    parts = status.get("containerStatuses", [])
    if kind == "Pod":
        state = next(
            (
                s["state"]["waiting"].get("reason", "Waiting")
                for s in parts
                if "waiting" in s.get("state", {})
            ),
            status.get("phase", "Pending"),
        )
        detail = f"{sum(bool(s.get('ready')) for s in parts)}/{len(spec['containers'])} ready · {sum(s['restartCount'] for s in parts)} restarts"
    elif kind in ("Deployment", "StatefulSet", "ReplicaSet", "DaemonSet"):
        ready = status.get("readyReplicas", status.get("numberReady", 0))
        total = spec.get("replicas", status.get("desiredNumberScheduled", 1))
        state = "Ready" if ready == total else "Progressing"
        detail = f"{ready}/{total} ready"
    elif kind == "Service":
        state = spec.get("type", "ClusterIP")
        detail = ", ".join(
            str(p["port"]) + "/" + p.get("protocol", "TCP") for p in spec.get("ports", [])
        )
    elif kind == "Event":
        state = item.get("type", "")
        detail = item.get("reason", "") + " · " + item.get("message", "")[:300]
    elif kind == "Ingress":
        state = spec.get("ingressClassName", "Ingress")
        detail = ", ".join(p.get("host", "*") for p in spec.get("rules", []))
    elif kind == "Job":
        state = (
            "Complete"
            if status.get("succeeded")
            else "Failed"
            if status.get("failed")
            else "Running"
        )
        detail = str(status.get("succeeded", 0)) + " succeeded"
    else:
        state = status.get("phase", "")
        detail = (
            spec.get("storageClassName", "")
            + " "
            + status.get("capacity", {}).get("storage", "")
        )
    return dict(
        kind=kind,
        name=meta["name"],
        id=meta["uid"],
        state=state,
        detail=ci.redact(detail),
        parents=[o["uid"] for o in meta.get("ownerReferences", [])],
        containers=[
            c["name"]
            for field in ("containers", "initContainers", "ephemeralContainers")
            for c in spec.get(field, [])
            if c.get("name")
        ]
        if kind == "Pod"
        else [],
        labels=meta.get("labels", {}),
        selector=spec.get("selector", {}) if kind == "Service" else {},
        **route_details(item),
    )


def overview(r, ns):
    names = json.loads(kube(r, "get", "namespaces", "-o", "json"))
    nodes = json.loads(kube(r, "get", "nodes", "-o", "json"))
    entries = json.loads(kube(r, "get", ",".join(KINDS), "-n", ns, "-o", "json"))[
        "items"
    ]
    rows = [describe(e) for e in entries if e["kind"] not in ("Event", "EndpointSlice")] + [
        describe(e)
        for e in sorted(
            (e for e in entries if e["kind"] == "Event"),
            key=lambda e: e["metadata"]["creationTimestamp"],
            reverse=True,
        )[:80]
    ]
    services = {o["name"]: o for o in rows if o["kind"] == "Service"}
    pods = {o["id"]: o for o in rows if o["kind"] == "Pod"}
    for obj in entries:
        if obj["kind"] == "EndpointSlice":
            meta = obj["metadata"]
            svc = services.get(meta.get("labels", {}).get("kubernetes.io/service-name"))
            if not svc or any(o["kind"] == "Service" and o["uid"] != svc["id"]
                              for o in meta.get("ownerReferences", [])):
                continue
            for ep in obj.get("endpoints", []):
                ref = ep.get("targetRef", {})
                uid = ref.get("uid")
                if ref.get("kind") == "Pod" and uid in pods:
                    # A dual-stack pod can occur in multiple slices. Unspecified
                    # readiness is accepted by Kubernetes consumers.
                    ready = ep.get("conditions", {}).get("ready") is not False
                    svc["endpoints"][uid] = ready or svc["endpoints"].get(uid, False)
        elif obj["kind"] == "Event":
            pod = pods.get(obj.get("involvedObject", {}).get("uid"))
            if pod and obj.get("type") == "Warning":
                at = obj.get("lastTimestamp") or obj.get("eventTime") or obj["metadata"]["creationTimestamp"]
                if at >= pod.get("warningAt", ""):
                    pod.update(warningAt=at, warning=ci.redact(obj.get("message", "")[:300]))
    for svc in services.values():
        selector = svc["selector"]
        for pod in pods.values():
            if pod["id"] in svc["endpoints"] or (selector and all(
                pod["labels"].get(k) == v for k, v in selector.items()
            )):
                pod["parents"].append(svc["id"])
    for ingress in (o for o in rows if o["kind"] == "Ingress"):
        for route in ingress["routes"]:
            service = services.get(route["service"])
            if service and ingress["id"] not in service["parents"]:
                service["parents"].append(ingress["id"])
    for row in rows:
        del row["labels"]
    releases = json.loads(infra.guest(r, "helm", "list", "-n", ns, "-o", "json"))
    return dict(
        namespace=ns,
        namespaces=[m["metadata"]["name"] for m in names["items"]],
        nodes=[
            dict(
                name=n["metadata"]["name"],
                arch=n["status"]["nodeInfo"]["architecture"],
                version=n["status"]["nodeInfo"]["kubeletVersion"],
            )
            for n in nodes["items"]
        ],
        objects=rows,
        releases=releases,
    )


def deploy(r, ns, name, image, port, arch):
    namespace(ns)
    namespace(name)
    ci.number(port, 1, 65535)
    ci.check(not ns.startswith("kube-"), "Use an application namespace.")
    labels = {"app.kubernetes.io/name": name, "app.kubernetes.io/managed-by": "kiln"}
    for kind in ("service", "deployment"):
        current = kube(
            r, "get", kind, name, "-n", ns, "--ignore-not-found", "-o", "json"
        )
        if current:
            meta = json.loads(current)["metadata"]
            ci.check(
                meta.get("labels", {}).get("app.kubernetes.io/managed-by") == "kiln",
                "Choose a different name. An unrelated workload already exists.",
            )
    loaded = load_image(r, image, arch)
    meta = dict(namespace=ns, name=name, labels=labels)
    container = dict(
        name="app",
        image=image,
        imagePullPolicy="Never",
        ports=[dict(containerPort=port)],
        readinessProbe=dict(
            tcpSocket=dict(port=port), periodSeconds=2, failureThreshold=10
        ),
    )
    workload = dict(
        apiVersion="apps/v1",
        kind="Deployment",
        metadata=meta,
        spec=dict(
            replicas=1,
            selector=dict(matchLabels=labels),
            template=dict(
                metadata=dict(labels=labels),
                spec=dict(automountServiceAccountToken=False, containers=[container]),
            ),
        ),
    )
    service = dict(
        apiVersion="v1",
        kind="Service",
        metadata=meta,
        spec=dict(selector=labels, ports=[dict(port=port, targetPort=port)]),
    )
    kube(
        r,
        "apply",
        "-f",
        "-",
        data=json.dumps(
            dict(kind="List", apiVersion="v1", items=[workload, service])
        ).encode(),
    )
    kube(
        r,
        "rollout",
        "status",
        "deployment/" + name,
        "-n",
        ns,
        "--timeout=120s",
        timeout=135,
    )
    return dict(loaded, namespace=ns, name=name, port=port, ready=True)


def execute(action, r, args):
    ci.check(
        infra.info(r)["Running"] and r["phase"] == "ready", "Start this machine first."
    )
    ci.check(
        not getattr(args, "id", None) or args.id == r["id"], "Cluster identity changed."
    )
    if action == "containers":
        import kube_containers

        ci.check(r["driver"] != "docker", "Choose a Kubernetes cluster.")
        return kube_containers.snapshot(r)
    if action != "overview":
        infra.touch(r)
    if action == "load":
        return load_image(r, args.image, args.arch)
    ci.check(r["driver"] != "docker", "Choose a Kubernetes cluster.")
    ns = namespace(args.namespace)
    container = []
    if action in ("shell", "logs"):
        if args.container:
            container = ["-c", namespace(args.container)]
        if args.pod_uid:
            uid = kube(
                r,
                "get",
                "pod",
                resource(args.pod),
                "-n",
                ns,
                "-o",
                "jsonpath={.metadata.uid}",
            )
            ci.check(
                uid == args.pod_uid,
                "The selected pod was replaced. Refresh the container list.",
            )
    if action == "overview":
        return overview(r, ns)
    if action == "deploy":
        return deploy(r, ns, args.workload, args.image, args.port, args.arch)
    if action in ("kubectl", "helm", "shell"):
        extra = args.args
        if action == "shell":
            ci.check(
                sys.stdin.isatty() and sys.stdout.isatty(),
                "Open a terminal for an interactive session.",
            )
            cmd = [
                "tart",
                "exec",
                "-i",
                "-t",
                "node",
                "kubectl",
                "-n",
                ns,
                "exec",
                "-it",
                resource(args.pod),
                *container,
                "--",
                *(extra or ["sh"]),
            ]
            return dict(exit=sp.call(cmd, env=infra.env(r)))
        return dict(output=infra.guest(r, action, "-n", ns, *extra, timeout=600))
    if action == "logs":
        return dict(
            output=ci.redact(
                kube(
                    r,
                    "logs",
                    resource(args.pod),
                    "-n",
                    ns,
                    *(container or ["--all-containers"]),
                    *(["--previous"] if args.previous else []),
                    "--limit-bytes=60000",
                    "--tail=300",
                )
            )
        )
    if action == "yaml":
        return dict(
            output=kube(
                r, "get", args.kind, resource(args.target), "-n", ns, "-o", "yaml"
            )
        )
    if action in ("scale", "restart", "rollback"):
        dep = "deployment/" + resource(args.workload)
        command = (
            ["scale", dep, "--replicas=" + str(ci.number(args.replicas, 0, 20))]
            if action == "scale"
            else ["rollout", ("restart" if action == "restart" else "undo"), dep]
        )
        return dict(output=kube(r, *command, "-n", ns))
    raise ci.Issue("Unknown cluster command.")

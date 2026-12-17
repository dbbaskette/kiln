"""Project the visible fields only. Never return the pod spec, env or raw metrics."""

import json
import re
import subprocess as sp
import kiln_ci as ci


def quantity(value, cpu=False):
    if value is None:
        return None
    match = re.fullmatch(r"(\d+(?:\.\d+)?)([a-zA-Z]*)", value)
    if not match:
        return None
    units = (
        {"n": 1e-6, "u": 0.001, "m": 1, "": 1000}
        if cpu
        else {
            "": 1,
            "Ki": 1024,
            "Mi": 1024**2,
            "Gi": 1024**3,
            "Ti": 1024**4,
            "k": 1e3,
            "M": 1e6,
            "G": 1e9,
        }
    )
    unit = units.get(match[2])
    if unit is None:
        return None
    return round(float(match[1]) * unit / (1 if cpu else 1024**2), 2)


def project(items, metrics):
    owners = {}
    events = {}
    for obj in items:
        m = obj["metadata"]
        refs = m.get("ownerReferences", [])
        ref = next((o for o in refs if o.get("controller")), None)
        if ref:
            owners[m["uid"]] = ref
        if obj["kind"] == "Event":
            target = obj.get("involvedObject", {})
            if target.get("kind") == "Pod":
                events.setdefault(target.get("uid"), []).append(
                    dict(
                        at=obj.get("lastTimestamp")
                        or obj.get("eventTime")
                        or m["creationTimestamp"],
                        reason=obj.get("reason", ""),
                        message=ci.redact(obj.get("message", "")[:500]),
                    )
                )
    usage = {
        (p["metadata"]["namespace"], p["metadata"]["name"], c["name"]): (
            c.get("usage", {}),
            p.get("timestamp"),
        )
        for p in metrics
        for c in p.get("containers", [])
    }
    rows = []
    for pod in items:
        if pod["kind"] != "Pod":
            continue
        m = pod["metadata"]
        spec = pod["spec"]
        status = pod.get("status", {})
        uid = m["uid"]
        ns = m["namespace"]
        owner = owners.get(uid)
        if owner and owner.get("kind") in ("ReplicaSet", "Job"):
            owner = owners.get(owner.get("uid"), owner)
        for key, kind in (
            ("containers", "App"),
            ("initContainers", "Init"),
            ("ephemeralContainers", "Ephemeral"),
        ):
            statuses = {s["name"]: s for s in status.get(key[:-1] + "Statuses", [])}
            for c in spec.get(key, []):
                name = c["name"]
                role = (
                    "Sidecar"
                    if kind == "Init" and c.get("restartPolicy") == "Always"
                    else kind
                )
                s = statuses.get(name, {})
                state = s.get("state", {})
                terminated = state.get("terminated", {})
                last = terminated or s.get("lastState", {}).get("terminated", {})
                waiting = state.get("waiting", {})
                phase = (
                    "Running"
                    if "running" in state
                    else terminated.get("reason")
                    or waiting.get("reason")
                    or status.get("phase", "Pending")
                )
                sample, at = usage.get((ns, m["name"], name), ({}, None))
                if phase != "Running" or (at and at < m["creationTimestamp"]):
                    sample, at = {}, None
                limits = c.get("resources", {}).get("limits", {})
                rows.append(
                    dict(
                        uid=uid,
                        pod=m["name"],
                        namespace=ns,
                        name=name,
                        role=role,
                        node=spec.get("nodeName", ""),
                        owner=(
                            owner["kind"] + "/" + owner["name"]
                            if owner
                            else "Pod/" + m["name"]
                        ),
                        image=c["image"],
                        digest=s.get("imageID", ""),
                        ports=[
                            str(p["containerPort"]) + "/" + p.get("protocol", "TCP")
                            for p in c.get("ports", [])
                        ],
                        created=m["creationTimestamp"],
                        started=state.get("running", {}).get("startedAt"),
                        state=phase,
                        ready=s.get("ready", False),
                        restarts=s.get("restartCount", 0),
                        reason=last.get("reason"),
                        exitCode=last.get("exitCode"),
                        finished=last.get("finishedAt"),
                        message=ci.redact(waiting.get("message", "")[:400]),
                        cpu=quantity(sample.get("cpu"), True),
                        memory=quantity(sample.get("memory")),
                        cpuLimit=quantity(limits.get("cpu"), True),
                        memoryLimit=quantity(limits.get("memory")),
                        sampled=at,
                    )
                )
    return dict(
        containers=rows,
        events={
            uid: sorted(v, key=lambda e: e["at"], reverse=True)[:12]
            for uid, v in events.items()
        },
    )


def snapshot(r):
    from cluster import kube

    items = json.loads(
        kube(r, "get", "pods,replicasets,jobs,events", "-A", "-o", "json", timeout=25)
    )["items"]
    try:
        metrics = json.loads(
            kube(r, "get", "--raw", "/apis/metrics.k8s.io/v1beta1/pods", timeout=8)
        )["items"]
    except (ci.Issue, sp.TimeoutExpired, ValueError, KeyError):
        metrics = []
    return project(items, metrics)

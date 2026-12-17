"""Host kubectl access for interactive clusters only. TLS terminates in the guest."""

import base64
import datetime
import copy
import fcntl
import json
import os
from pathlib import Path
import secrets
import socket
import socketserver
import ssl
import subprocess as sp
import sys
import threading
import time
import urllib.parse

if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    os.umask(0o077)
import bridge
import infra
import kiln_ci as ci
import kube_config as kc

API = "client.authentication.k8s.io/v1"
SCRIPT = str(Path(__file__).resolve())
EDITED = "Kiln’s kubeconfig entries were edited. Review them before reconnecting."


def default_config():
    paths = list(
        dict.fromkeys(filter(None, os.environ.get("KUBECONFIG", "").split(os.pathsep)))
    )
    ci.check(
        len(paths) <= 1,
        "KUBECONFIG lists multiple files. Choose a single kubeconfig for this cluster.",
    )
    return paths[0] if paths else str(ci.HOME / ".kube/config")


def permitted(r):
    ci.check(
        r["driver"] in ("kind", "k3s") and not r.get("run"),
        "Choose an interactive cluster.",
    )


def account(r):
    return "kiln-reader-" + ci.identifier(r["id"])


def prepare(r):
    from cluster import kube

    name = account(r)
    # Bind a dedicated identity instead of copying either distribution's admin key.
    group = "rbac.authorization.k8s.io"
    meta = dict(name=name)
    items = [
        dict(
            apiVersion="v1",
            kind="ServiceAccount",
            metadata=dict(meta, namespace="kube-system"),
            automountServiceAccountToken=False,
        ),
        dict(
            apiVersion=group + "/v1",
            kind="ClusterRole",
            metadata=meta,
            rules=[
                dict(
                    apiGroups=[api],
                    resources=resources.split(),
                    verbs=["get", "list", "watch"],
                )
                for api, resources in [
                    (
                        "",
                        "namespaces nodes pods pods/log services endpoints persistentvolumeclaims events",
                    ),
                    ("apps", "deployments replicasets daemonsets statefulsets"),
                    ("batch", "jobs cronjobs"),
                    ("networking.k8s.io", "ingresses"),
                    ("metrics.k8s.io", "pods nodes"),
                    ("events.k8s.io", "events"),
                ]
            ],
        ),
        dict(
            apiVersion=group + "/v1",
            kind="ClusterRoleBinding",
            metadata=meta,
            subjects=[dict(kind="ServiceAccount", name=name, namespace="kube-system")],
            roleRef=dict(kind="ClusterRole", name=name, apiGroup=group),
        ),
    ]
    kube(
        r,
        "apply",
        "-f",
        "-",
        data=json.dumps(dict(apiVersion="v1", kind="List", items=items)).encode(),
    )
    # Project only the public CA and server inside the guest.
    info = kube(
        r,
        "config",
        "view",
        "--minify",
        "--flatten",
        "--raw",
        "-o",
        "jsonpath={.clusters[0].cluster.server}{' '}{.clusters[0].cluster.certificate-authority-data}",
    )
    server, ca = info.strip().split()
    url = urllib.parse.urlsplit(server)
    ci.check(
        url.scheme == "https"
        and url.hostname in ("127.0.0.1", "localhost")
        and url.port,
        "Expected a guest-local TLS endpoint.",
    )
    return url.port, ca


def records(r, a):
    name = a["name"]
    return dict(
        clusters=dict(
            name=name,
            cluster={"server": a["server"], "certificate-authority-data": a["ca"]},
        ),
        contexts=dict(name=name, context=dict(cluster=name, user=name)),
        users=dict(
            name=name,
            user=dict(
                exec=dict(
                    apiVersion=API,
                    command="/usr/bin/python3",
                    args=["-I", SCRIPT, "credential", r["name"], r["id"]],
                    interactiveMode="Never",
                    provideClusterInfo=True,
                )
            ),
        ),
    )


def owned(config, a):
    # kubectl config use-context may add empty exec defaults when reserializing.
    actual = copy.deepcopy(config.entries(a["name"]))
    ex = actual.get("users", {}).get("user", {}).get("exec", {})
    if not isinstance(ex, dict):
        return False
    for key in ("env", "installHint"):
        if not ex.get(key):
            ex.pop(key, None)
    return actual == a["records"]


def credential(name, uid):
    r = infra.read(name)
    permitted(r)
    a = r.get("access") or {}
    requested = json.loads(os.environ["KUBERNETES_EXEC_INFO"])["spec"]["cluster"]
    ci.check(
        r["id"] == uid
        and r["phase"] == "ready"
        and a.get("server") == requested.get("server")
        and a.get("ca") == requested.get("certificate-authority-data")
        and live(r, a),
        "Cluster connection changed. Reconnect in Kiln.",
    )
    token = infra.guest(
        r,
        "kubectl",
        "-n",
        "kube-system",
        "create",
        "token",
        account(r),
        "--duration=10m",
        timeout=15,
    ).strip()
    infra.keep_alive(r)
    ci.check(token and len(token) < 32768, "Missing cluster credential.")
    until = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=8)
    print(
        json.dumps(
            dict(
                apiVersion=API,
                kind="ExecCredential",
                status=dict(
                    token=token,
                    expirationTimestamp=until.strftime("%Y-%m-%dT%H:%M:%SZ"),
                ),
            )
        )
    )


def marker(r):
    return infra.home(r) / "api-relay.json"


def live(r, a):
    try:
        path = marker(r)
        f = ci.load(path, {})
        return bool(
            f.get("nonce")
            and f["nonce"] == a.get("nonce")
            and time.time() - path.stat().st_mtime < 12
        )
    except FileNotFoundError:
        return False


def relay(r, fd, guest_port, nonce):
    server = socketserver.ThreadingTCPServer(
        ("127.0.0.1", 0), bridge.Connection, bind_and_activate=False
    )
    server.socket.close()
    server.socket = socket.socket(fileno=fd)
    server.daemon_threads = True
    server.timeout = 0.5
    server.children = set()
    server.machine = r
    server.capacity = threading.BoundedSemaphore(32)
    server.command = ["python3", "-c", bridge.RELAY, str(guest_port)]
    tick = keepalive = 0
    with server:
        try:
            while ci.load(marker(r), {}).get("nonce") == nonce:
                if time.monotonic() >= tick:
                    if not infra.info(r)["Running"]:
                        break
                    if r["idle"] and server.children and time.monotonic() >= keepalive:
                        infra.keep_alive(r)
                        keepalive = time.monotonic() + 20
                    if ci.load(marker(r), {}).get("nonce") != nonce:
                        break
                    os.utime(marker(r), None)
                    tick = time.monotonic() + 3
                server.handle_request()
        finally:
            for p in server.children.copy():
                bridge.close(p)


def close(r):
    if not r.get("access"):
        return
    marker(r).unlink(missing_ok=True)
    # The child owns this lease for the lifetime of the listening socket.
    with (infra.home(r) / "api.lock").open("a") as f:
        for _ in range(100):
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                marker(r).unlink(missing_ok=True)
                return
            except BlockingIOError:
                time.sleep(0.1)
    raise ci.Issue("Waiting for the cluster connection to close. Retry shortly.")


def launch(r, a, guest_port):
    close(r)
    with socket.socket() as sock, (infra.home(r) / "api.lock").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", a.get("port", 0)))
        sock.listen(32)
        port = sock.getsockname()[1]
        a.update(
            port=port,
            server="https://127.0.0.1:" + str(port),
            nonce=secrets.token_hex(16),
        )
        ci.write(marker(r), dict(nonce=a["nonce"]))
        sp.Popen(
            [
                sys.executable,
                "-I",
                SCRIPT,
                "serve",
                r["name"],
                r["id"],
                str(sock.fileno()),
                str(guest_port),
                a["nonce"],
            ],
            pass_fds=(sock.fileno(), lease.fileno()),
            start_new_session=True,
            stdin=sp.DEVNULL,
            stdout=sp.DEVNULL,
            stderr=sp.DEVNULL,
        )
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cadata=base64.b64decode(a["ca"], validate=True).decode())
    with socket.create_connection(("127.0.0.1", port), timeout=12) as conn:
        with ctx.wrap_socket(conn, server_hostname="127.0.0.1"):
            pass


def connect(r, path=None, repair=False):
    permitted(r)
    ci.check(
        r["phase"] == "ready" and infra.info(r)["Running"], "Start this cluster first."
    )
    a = dict(r.get("access") or {})
    target = Path(path or a.get("path") or default_config()).expanduser()
    ci.check(
        not a or a["path"] == str(target), "Disconnect the previous kubeconfig first."
    )
    cfg = kc.Config(target)
    if a:
        ci.check(owned(cfg, a) or not cfg.entries(a["name"]), EDITED)
        if live(r, a) and cfg.entries(a["name"]) and not repair:
            return
    else:
        base = "kiln-" + r["name"]
        name = base
        if cfg.entries(name) or cfg.current == name:
            name += "-" + r["id"][:8]
        ci.check(
            not cfg.entries(name) and cfg.current != name,
            "Choose a different context name.",
        )
        a.update(path=str(target), name=name)
    port, a["ca"] = prepare(r)
    try:
        launch(r, a, port)
        a["records"] = records(r, a)
        cfg.change(a["name"], a["records"])
        cfg.commit()
    except BaseException:
        close(dict(r, access=a))
        raise
    r.update(access=a, autoAccess=True)
    r.pop("accessError", None)
    infra.save(r)


def automatic(r):
    if r.get("run") or r["driver"] == "docker" or not r.get("autoAccess", True):
        return
    try:
        with infra.lock("kubeconfig"):
            connect(r, r.get("configPath"), repair=True)
    except Exception as error:
        r["accessError"] = (
            str(error)
            if isinstance(error, ci.Issue)
            else "Mac connection failed. Check the kubeconfig path and local port, then retry."
        )
        infra.save(r)


def disconnect(r, cfg, restore):
    a = r["access"]
    if cfg.entries(a["name"]):
        ci.check(owned(cfg, a), EDITED)
        cfg.change(a["name"], {})
    if cfg.current == a["name"]:
        old = a.get("previous") if restore else ""
        ci.check(
            not old or "contexts" in cfg.entries(old),
            "The previous context no longer exists.",
        )
        cfg.next["current-context"] = old or ""
    cfg.commit()
    close(r)
    del r["access"]
    r.pop("configPath", None)
    r.pop("accessError", None)
    r["autoAccess"] = False
    infra.save(r)


def remove(r):
    if r.get("access"):
        with infra.lock("kubeconfig"):
            disconnect(r, kc.Config(r["access"]["path"]), False)


def action(r, args):
    permitted(r)
    ci.check(r["id"] == args.id, "Cluster identity changed.")
    with infra.lock("kubeconfig"):
        op = args.action
        if op == "connect" or (
            op == "ensure"
            and r.get("autoAccess", True)
            and not r.get("accessError")
            and not live(r, r.get("access", {}))
            and r["phase"] == "ready"
            and infra.info(r)["Running"]
        ):
            connect(r, args.config or r.get("configPath"), repair=op == "connect")
        a = r.get("access")
        if not a:
            ci.check(op in ("status", "ensure"), "Connect this cluster first.")
            return dict(
                path=r.get("configPath")
                or os.environ.get("KUBECONFIG")
                or str(ci.HOME / ".kube/config"),
                error=r.get("accessError"),
                connected=False,
            )
        cfg = kc.Config(a["path"])
        online = live(r, a) and r["phase"] == "ready"
        if op in ("switch", "restore", "disconnect"):
            ci.check(cfg.version == args.expect, kc.CHANGED)
            if op == "disconnect":
                disconnect(r, cfg, args.restore_previous)
                return dict(path=str(cfg.path), connected=False)
            ci.check(owned(cfg, a), EDITED)
            if op == "switch":
                ci.check(online, "Start this cluster first.")
                if cfg.current != a["name"]:
                    a["previous"] = cfg.current
                    cfg.next["current-context"] = a["name"]
            else:
                old = a.get("previous")
                ci.check(
                    cfg.current == a["name"]
                    and old is not None
                    and (not old or "contexts" in cfg.entries(old)),
                    kc.CHANGED,
                )
                cfg.next["current-context"] = old
                a.pop("previous", None)
            cfg.commit()
            infra.save(r)
        if cfg.current != a["name"] and "previous" in a:
            a.pop("previous")
            infra.save(r)
        valid = owned(cfg, a)
        return dict(
            path=a["path"],
            context=a["name"],
            current=cfg.current,
            previous=a.get("previous") if cfg.current == a["name"] else None,
            version=cfg.version,
            endpoint=a["server"],
            connected=online and valid,
            error=r.get("accessError") or (None if valid else EDITED),
        )


if __name__ == "__main__":
    try:
        mode, name, uid, *rest = sys.argv[1:]
        if mode == "credential":
            credential(name, uid)
        elif mode == "serve":
            r = infra.read(name)
            permitted(r)
            ci.check(r["id"] == uid, "Cluster changed.")
            relay(r, int(rest[0]), int(rest[1]), rest[2])
    except Exception:
        sys.exit("Kiln could not connect. Check Kubernetes → kubectl access.")

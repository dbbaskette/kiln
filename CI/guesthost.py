"""One-shot host handler. The guest never supplies the grant or the target."""

import os
import sys
import json
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import hub  # noqa: E402


def handle(data):
    message = data["request"]
    try:
        catalog = hub.read()
        grant = hub.scope([data["target"]], data=catalog)
        if catalog["revision"] != data["revision"]:
            grant = None
        result = hub.respond(grant, message["method"], message.get("params", {}))
        return dict(id=message.get("id"), jsonrpc="2.0", result=result)
    except Exception:
        return dict(
            id=message.get("id"),
            jsonrpc="2.0",
            error=dict(code=-32600, message="Request unavailable."),
        )


if __name__ == "__main__":
    os.umask(0o077)
    print(json.dumps(handle(json.load(sys.stdin))))

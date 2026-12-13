#!/usr/bin/env python3
"""Kiln guest MCP adapter. Python 3.9+, standard library, no network."""

import json
from pathlib import Path
import sys
import time
import uuid


def call(request):
    root = Path(__file__).resolve().parent
    stamp = uuid.uuid4().hex
    tmp = root / (stamp + ".tmp")
    dest = root / (stamp + ".ask")
    reply = root / (stamp + ".reply")
    data = json.dumps(request).encode()
    if len(data) > 65536:
        raise ValueError("MCP request exceeds 64 KB")
    try:
        with tmp.open("xb") as f:
            f.write(data)
        tmp.rename(dest)
        until = time.monotonic() + 25
        while time.monotonic() < until:
            try:
                with reply.open("rb") as f:
                    return json.loads(f.read(1048576))
            except FileNotFoundError:
                time.sleep(0.06)
        raise TimeoutError
    finally:
        for f in (tmp, dest, reply):
            f.unlink(missing_ok=True)


if __name__ == "__main__":
    for line in sys.stdin.buffer:
        request = {}
        try:
            request = json.loads(line)
            if "id" not in request:
                continue
            result = call(request)
        except Exception:
            result = dict(
                jsonrpc="2.0",
                id=request.get("id") if isinstance(request, dict) else None,
                error=dict(
                    code=-32001,
                    message="Kiln unavailable. Check assignment, host and guest share.",
                ),
            )
        print(json.dumps(result), flush=True)

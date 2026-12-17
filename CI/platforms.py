"""Read platform metadata through the same image store as the app."""

import json
import subprocess as sp
import kiln_ci as ci


def check(ref, preference="automatic"):
    ci.check(preference in ("automatic", "arm64", "amd64"), "Unknown platform.")
    result = sp.run(
        [ci.ENGINE, "platforms", ref, preference],
        capture_output=True,
        text=True,
        timeout=45,
    )
    if result.returncode:
        ci.check(
            "Unknown action" in result.stderr,
            "Could not resolve image platforms. " + result.stderr.strip()[:250],
        )
        # Source CLI paired with an earlier signed helper.
        rows = json.loads(sp.check_output([ci.ENGINE, "list"], timeout=40))
        choices = [row["architecture"] for row in rows if row["reference"] == ref]
        if not choices:
            return dict(
                platforms=[],
                selected="unknown",
                detail="Rebuild the container helper to inspect registry platforms.",
            )
    else:
        choices = json.loads(result.stdout)
    arch = next(
        (
            a
            for a in ("arm64", "amd64")
            if a in choices and preference in ("automatic", a)
        ),
        None,
    )
    ci.check(
        arch,
        "No compatible Linux image. Choose another tag, rebuild for ARM64, or use a full x86 VM.",
    )
    return dict(
        platforms=choices,
        selected=arch,
        detail="Native ARM64"
        if arch == "arm64"
        else "Intel apps via Rosetta. Use a full x86 VM for Intel kernel requirements.",
    )

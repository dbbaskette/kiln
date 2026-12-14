"""Local Trivy comparison, expiring exceptions and Package Library inventory scans."""
import collections
import fcntl
import hashlib
import json
import math
import time
from urllib.parse import quote

import tart_ci as ci

CACHE_ID = "0" * 32
FIELDS = ("rule", "severity", "target", "package", "installed", "fixed")


def identify(rows):
    """Do not include secret contents or mutable fix recommendations in the key."""
    occurrences = collections.Counter()
    result = {}
    for item in rows:
        row = {k: item.get(k, "") for k in FIELDS}
        ci.check(all(isinstance(v, str) for v in row.values()) and row["rule"]
                 and row["severity"] in ("HIGH", "CRITICAL"), "Invalid scan summary.")
        if item.get("line"):
            row["line"] = int(item["line"])
        key = tuple(row[k] for k in FIELDS if k != "fixed") + (row.get("line", 0),)
        if item.get("purl"):
            row["purl"] = ci.string(item["purl"])
            key += (row["purl"],)
        occurrences[key] += 1
        digest = hashlib.sha256(json.dumps([key, occurrences[key]]).encode()).hexdigest()
        result[digest] = dict(row, id=digest)
    return result


def scans(project):
    for file in (ci.ROOT / "runs").glob("*/run.json"):
        record = ci.load(file)
        if not record or record.get("project") != project or record["id"] != file.parent.name:
            continue
        for index, step in enumerate(record["steps"], 1):
            if "findings" in step and step.get("finished"):
                yield step["finished"], record["id"], index


def reports(project):
    return sorted(scans(project), reverse=True)


def summary(entry):
    _, uid, index = entry
    path = ci.ROOT / "runs" / ci.identifier(uid) / "results" / f"{index:02}" / "findings.json"
    ci.check(path.is_file() and path.resolve() == ci.ROOT.resolve() / path.relative_to(ci.ROOT) and path.stat().st_size <= 128*1024*1024,
             "Prior scan summary is unavailable. Restore its findings.json to compare.")
    return identify(ci.load(path))


def decision_file(project):
    return ci.ROOT / "risks" / (ci.identifier(project) + ".json")


def active(decision):
    return decision is not None and decision["expires"] > time.time()


def compare(project, current, prior, decisions, policy):
    previous = summary(prior) if prior else {}
    pending = set()
    if prior:
        saved = ci.load(ci.ROOT / "runs" / prior[1] / "security.json", {})
        if saved.get("policy") == "block-new":
            pending.update(saved.get("introduced", []))
    introduced = set(current) & pending
    if prior:
        introduced.update(current.keys() - previous.keys())
    rows = []
    for key, row in current.items():
        risk = decisions.get(key)
        if risk and not active(risk):
            introduced.add(key)
        change = "existing" if key in previous else "new"
        rows.append(dict(row, change=change))
    for key in previous.keys() - current.keys():
        rows.append(dict(previous[key], change="resolved"))
    gated = set(current) if policy == "block" else introduced if policy == "block-new" else set()
    blocked = [key for key in gated if not active(decisions.get(key))]
    return dict(policy=policy, previous=prior[1] if prior else None, rows=rows,
                introduced=sorted(introduced), blocked=len(blocked))


def present(report, decisions, historical=False):
    for row in report["rows"]:
        if row["change"] == "resolved":
            continue
        decision = decisions.get(row["id"])
        if decision:
            row["risk"] = decision
            if historical or active(decision):
                row["change"] = "accepted"
    report["rows"].sort(key=lambda r: (r["severity"], r["rule"], r["target"], r["package"]))
    return report


def record(job, findings, state):
    project = job.record["project"]
    history = reports(project)
    decisions = ci.load(decision_file(project), {})
    policy = job.config.get("security", "off")
    report = compare(project, identify(findings), history[0] if history else None, decisions, policy)
    # Resolving a finding ends its exception, even if the same issue later returns.
    current = {r["id"] for r in report["rows"] if r["change"] != "resolved"}
    if decisions.keys() - current:
        decisions = {k: v for k, v in decisions.items() if k in current}
        ci.write(decision_file(project), decisions)
    report["acceptedAtScan"] = {k: d for k, d in decisions.items() if active(d)}
    ci.write(job.dir / "security.json", report)
    view = present(report, decisions)
    counts = collections.Counter(r["change"] for r in view["rows"])
    state.update(findings=len(findings), changes=dict(counts), blocked=report["blocked"], policy=policy)
    job.log(" • ".join(f"{counts[k]} {k}" for k in ("new", "existing", "resolved", "accepted")) + "\n")
    if policy == "block-new" and not history:
        job.log("First successful scan establishes the Block new baseline.\n")
    ci.check(not report["blocked"], f"Blocked by security policy ({report['blocked']} findings).")


def review(uid, update=None):
    directory = ci.ROOT / "runs" / ci.identifier(uid)
    record = ci.load(directory / "run.json", {})
    project = ci.identifier(record.get("project"))
    history = reports(project)
    index = next((i for i, entry in enumerate(history) if entry[1] == uid), None)
    ci.check(index is not None, "No completed report for this run.")
    report = ci.load(directory / "security.json")
    if report is None:
        # Legacy scans only have a sanitized findings.json.
        prior = history[index+1] if len(history) > index+1 else None
        report = compare(project, summary(history[index]), prior, {}, "unknown")
    path = decision_file(project)
    decisions = ci.load(path, {})
    if update is not None:
        ci.check(index == 0 and isinstance(update, dict), "Open the latest scan to change accepted risks.")
        key = update.get("id")
        ci.check(any(r["id"] == key and r["change"] != "resolved" for r in report["rows"]),
                 "Choose an unresolved finding in the latest scan.")
        if update.get("revoke") is True:
            decisions.pop(key, None)
        else:
            reason = ci.string(update.get("reason")).strip()
            expires = update.get("expires")
            ci.check(len(reason) <= 500 and isinstance(expires, (float, int)) and math.isfinite(expires)
                     and expires > time.time(), "Provide a reason of up to 500 characters and a future expiration.")
            decisions[key] = dict(reason=reason, expires=expires)
        ci.write(path, decisions)
    saved = report.pop("acceptedAtScan", {})
    report.update(latest=index == 0)
    return present(report, decisions if index == 0 else saved, historical=index != 0)


def change(uid, update):
    with (ci.ROOT / "queue.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ci.Issue("Wait for the active run to finish before editing exceptions.")
        return review(uid, update)


def inventory_bom(packages):
    components = []
    for p in packages:
        name, version = p["name"], p["version"]
        if p["kind"] == "npm":
            coordinate = "npm/" + quote(name, safe="/")
        elif p["kind"] in ("Gradle", "Maven"):
            coordinate = "maven/" + quote(name.replace(":", "/"), safe="/")
        else:
            system = {"pip": "pypi", "Cargo": "cargo", "Go": "golang", "SwiftPM": "swift"}[p["kind"]]
            coordinate = system + "/" + quote(("github.com/" if system == "swift" else "")+name, safe="/")
        ref = "pkg:" + coordinate + "@" + quote(version, safe="")
        components.append(dict(type="library", name=name, version=version, purl=ref, **{"bom-ref": ref}))
    components = list({p["purl"]: p for p in components}.values())
    return dict(bomFormat="CycloneDX", specVersion="1.5", version=1, components=components)


def verify_coverage(report, bom):
    expected = {p["purl"] for p in bom["components"]}
    actual = {(p.get("Identifier") or {}).get("PURL") or (p.get("PkgIdentifier") or {}).get("PURL")
              for target in report.get("Results", []) for p in target.get("Packages", [])}
    ci.check(expected and actual == expected, "Incomplete package inventory in Trivy report. No baseline updated.")


class CacheScan(ci.Pipeline):
    def capture(self):
        # Collect after taking the queue lock so a concurrent build cannot change the inventory.
        pass

    def execute(self):
        packages = ci.package_library().inventory(ci.ROOT)["packages"]
        ci.check(packages, "No shared package versions to scan.")
        bom = inventory_bom(sorted(packages, key=lambda p: (p["kind"], p["name"], p["version"])))
        ci.write(self.source / "bom.json", bom)
        self.record.update(packageCount=len(packages),
                           fingerprint=hashlib.sha256((self.source / "bom.json").read_bytes()).hexdigest())
        self.log(f"Checking {len(packages)} cached versions with Trivy.\n")
        super().execute()

    def planned_steps(self):
        return [dict(ci.scan_step(), run="trivy sbom --cache-dir /cache/db --no-progress --list-all-pkgs "
                     "--severity HIGH,CRITICAL --format json --output /results/trivy.json /source/bom.json")]

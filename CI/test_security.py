import json
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import security
import kiln_ci as ci
import test_local


class SecurityTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.results = []
        self.trivy = patch.object(ci.Pipeline, "run_container", self.fake_container)
        self.trivy.start()
        self.addCleanup(self.trivy.stop)
        signals = patch.object(ci.signal, "signal")
        signals.start()
        self.addCleanup(signals.stop)
        self.configure("block-new")

    def configure(self, policy):
        project = ci.project_for(self.repo, dict(self.config, security=policy))
        ci.write(ci.project_file(self.id), project)

    def fake_container(self, spec, output, state):
        if "trivy fs" in spec["command"][-1]:
            ci.write(output / "trivy.json", dict(ArtifactType="filesystem", Results=self.results))

    def run_scan(self, *rules):
        self.results = [dict(Target="console/Dockerfile", Misconfigurations=[
            dict(Severity="HIGH", ID=key) for key in rules])]
        result = ci.dispatch("run", self.id, "scan")
        self.assertTrue(result["cleaned"])
        return result

    def test_regression_retries_recovery_and_reintroduction(self):
        first = self.run_scan("old")
        self.assertEqual(first["status"], "Passed")
        self.assertEqual(first["scan"]["changes"], {"new": 1})
        again = self.run_scan("old")
        self.assertEqual(again["scan"]["changes"], {"existing": 1})
        for _ in range(2):
            blocked = self.run_scan("old", "new")
            self.assertEqual(blocked["status"], "Failed")
            self.assertEqual(blocked["scan"]["blocked"], 1)
        full = ci.dispatch("run", self.id, "full")
        self.assertEqual(full["steps"][1]["status"], "Skipped")
        fixed = self.run_scan("old")
        self.assertEqual(fixed["scan"]["changes"], {"existing": 1, "resolved": 1})
        self.assertEqual(fixed["status"], "Passed")
        self.assertEqual(self.run_scan("old", "new")["status"], "Failed")
        self.assertFalse(security.review(first["id"])["latest"])

    def test_scan_failure_does_not_replace_legacy_baseline(self):
        first = self.run_scan("old")
        (Path(first["directory"]) / "security.json").unlink()
        self.assertEqual(security.review(first["id"])["rows"][0]["change"], "new")
        with patch.object(ci.Pipeline, "run_container", side_effect=ci.Issue("scanner unavailable")):
            fail = self.run_scan("old", "new")
        self.assertNotIn("scan", fail)
        again = self.run_scan("old", "new")
        self.assertEqual(security.review(again["id"])["previous"], first["id"])
        self.assertEqual(again["status"], "Failed")

    def test_accept_expire_revoke_resolve_and_historical_snapshot(self):
        self.run_scan()
        result = self.run_scan("DS-0002")
        key = security.review(result["id"])["rows"][0]["id"]
        decision = dict(id=key, reason="fixture only", expires=time.time()+50)
        for bad in [dict(decision, reason=" "), dict(decision, expires=0), dict(decision, id="unknown")]:
            with self.assertRaises(ci.Issue):
                security.change(result["id"], bad)
        accepted = security.change(result["id"], decision)
        self.assertEqual(accepted["rows"][0]["change"], "accepted")
        allowed = self.run_scan("DS-0002")
        self.assertEqual(allowed["status"], "Passed")
        self.assertEqual(allowed["scan"]["changes"], {"accepted": 1})
        with self.assertRaises(ci.Issue):
            security.change(result["id"], decision)
        security.change(allowed["id"], dict(id=key, revoke=True))
        retry = self.run_scan("DS-0002")
        self.assertEqual(retry["status"], "Failed")
        self.assertEqual(security.review(allowed["id"])["rows"][0]["change"], "accepted")
        security.change(retry["id"], decision)
        path = security.decision_file(self.id)
        ci.write(path, {key: dict(expires=1, reason="temporary")})
        self.assertEqual(self.run_scan("DS-0002")["status"], "Failed")
        self.run_scan()
        self.assertEqual(ci.load(path), {})
        self.assertEqual(self.run_scan("DS-0002")["status"], "Failed")

    def test_project_isolation_and_full_block(self):
        self.configure("block")
        result = self.run_scan("old")
        self.assertEqual(result["status"], "Failed")
        key = security.review(result["id"])["rows"][0]["id"]
        security.change(result["id"], dict(id=key, reason="only this checkout", expires=time.time()+500))
        self.assertEqual(self.run_scan("old")["status"], "Passed")
        self.assertFalse(security.decision_file("2"*32).exists())
        self.assertEqual(self.run_scan("old", "new")["scan"]["blocked"], 1)
        self.configure("report")
        self.assertEqual(self.run_scan("old", "new")["status"], "Passed")

    def test_exact_identity_and_secret_redaction(self):
        path = self.repo / "scan"
        ci.write(path, dict(ArtifactType="filesystem", Results=[dict(Target="a", Secrets=[
            dict(Severity="HIGH", RuleID="token", StartLine=i, Match="private-value") for i in (1, 2)])]))
        indexed = security.identify(ci.read_findings(path))
        self.assertEqual(2, len(indexed))
        self.assertNotIn("private-value", json.dumps(indexed))
        row = dict(rule="CVE-1", severity="HIGH", package="lib", installed="1", target="lock")
        key = security.identify([row]).keys()
        self.assertEqual(key, security.identify([dict(row, fixed="2")]).keys())
        for change in [dict(installed="2"), dict(severity="CRITICAL"), dict(target="other")]:
            self.assertNotEqual(key, security.identify([dict(row, **change)]).keys())

    def test_coverage_distinguishes_ecosystems(self):
        bom = security.inventory_bom([dict(kind=k, name="ambiguous", version="1") for k in ("npm","pip")])
        with self.assertRaises(ci.Issue):
            security.verify_coverage(dict(Results=[dict(Packages=[dict(Name="ambiguous", Version="1",
                Identifier=dict(PURL="pkg:npm/ambiguous@1"))])]), bom)

    def test_cache_scan_verifies_coverage_and_never_mounts_package_data(self):
        inventory = [dict(kind="npm", name="@scope/lib", version="1.0.0"),
                     dict(kind="Maven", name="org.example:lib", version="2.0")]
        bom = security.inventory_bom(inventory)
        self.assertEqual([p["purl"] for p in bom["components"]],
                         ["pkg:npm/%40scope/lib@1.0.0", "pkg:maven/org.example/lib@2.0"])
        def fake(spec, output, state):
            self.assertIn("trivy sbom", spec["command"][-1])
            mounts = spec["mounts"]
            self.assertTrue(all("public-" not in m["host"] for m in mounts))
            self.assertEqual(["bom.json"], [f.name for f in Path(mounts[0]["host"]).iterdir()])
            ci.write(output / "trivy.json", dict(ArtifactType="cyclonedx", Results=[dict(
                Packages=[dict(Name=p["name"], Version=p["version"], Identifier=dict(PURL=p["purl"])) for p in bom["components"]])]))
        with patch.object(ci.package_library(), "inventory", return_value=dict(packages=inventory)):
            with patch.object(ci.Pipeline, "run_container", side_effect=fake):
                result = ci.dispatch("scan-cache", "", "quick")
            self.assertEqual(result["status"], "Passed")
            self.assertEqual(result["packageCount"], 2)
            self.assertTrue(result["cleaned"])
            self.assertEqual(result["project"], security.CACHE_ID)
            self.assertFalse(security.reports(self.id))
            with self.assertRaises(ci.Issue):
                security.verify_coverage({"Results": []}, bom)
        self.assertEqual(ci.dispatch("scan-cache", "", "quick")["status"], "Failed")

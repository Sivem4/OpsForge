import copy
import unittest

from security_reports import count_blockers, count_secrets, validate_sbom


class SecurityReportsTest(unittest.TestCase):
    def setUp(self):
        self.os_result = {"Class": "os-pkgs", "Target": "image (ubuntu 24.04)", "Type": "ubuntu",
                          "Packages": [{"Name": "libc6", "Version": "1"}]}
        self.image = {"SchemaVersion": 2, "ArtifactType": "container_image", "Results": [self.os_result]}

    def test_clean_image(self):
        self.assertEqual(count_blockers(self.image), 0)
        self.os_result["Vulnerabilities"] = []
        self.assertEqual(count_blockers(self.image), 0)

    def test_blocking_severity(self):
        self.os_result["Vulnerabilities"] = [
            {"VulnerabilityID": "EXAMPLE-1", "Severity": "CRITICAL"},
            {"VulnerabilityID": "EXAMPLE-2", "Severity": "HIGH", "FixedVersion": "2"},
            {"VulnerabilityID": "EXAMPLE-3", "Severity": "HIGH", "FixedVersion": ""},
            {"VulnerabilityID": "EXAMPLE-4", "Severity": "MEDIUM", "FixedVersion": "2"},
        ]
        self.assertEqual(count_blockers(self.image), 2)

    def test_partial_or_malformed_image(self):
        for value in (None, False, [], [{}], [dict(self.os_result, Class="lang-pkgs")],
                      [dict(self.os_result, Packages=[])], [dict(self.os_result, Vulnerabilities=None)],
                      [dict(self.os_result, Vulnerabilities=[{}])],
                      [dict(self.os_result, Vulnerabilities=[{"VulnerabilityID": "X", "Severity": "BAD"}])],
                      [dict(self.os_result, Vulnerabilities=[{"VulnerabilityID": "X", "Severity": "HIGH", "FixedVersion": 3}])]):
            with self.subTest(value=value), self.assertRaises((ValueError, TypeError)):
                count_blockers(dict(self.image, Results=value))

    def test_locked_nuget_inventory(self):
        lock = {"version": 1, "dependencies": {"net10.0": {
            "Direct": {"type": "Direct", "resolved": "1.0"},
            "Transitive": {"type": "Transitive", "resolved": "2.0"},
            "Local": {"type": "Project"},
        }}}
        result = {"Class": "lang-pkgs", "Target": "packages.lock.json", "Type": "nuget",
                  "Packages": [{"Name": "direct", "Version": "1.0"}, {"Name": "Transitive", "Version": "2.0"}]}
        report = {"SchemaVersion": 2, "ArtifactType": "filesystem", "Results": [result]}
        self.assertEqual(count_blockers(report, lock), 0)
        result["Packages"].pop()
        with self.assertRaises(ValueError):
            count_blockers(report, lock)

    def test_locked_npm_includes_dev(self):
        lock = {"lockfileVersion": 3, "packages": {
            "": {"version": "0.1.0"},
            "node_modules/@scope/build-tool": {"version": "2.0.0", "dev": True},
            "node_modules/runtime": {"version": "1.0.0"},
        }}
        result = {"Class": "lang-pkgs", "Target": "package-lock.json", "Type": "npm",
                  "Packages": [{"Name": "@scope/build-tool", "Version": "2.0.0"}, {"Name": "runtime", "Version": "1.0.0"}]}
        report = {"SchemaVersion": 2, "ArtifactType": "filesystem", "Results": [result]}
        self.assertEqual(count_blockers(report, lock), 0)
        result["Packages"][0]["Version"] = "9.0.0"
        with self.assertRaises(ValueError):
            count_blockers(report, lock)

    def test_sbom_inventory(self):
        bom = {"bomFormat": "CycloneDX", "specVersion": "1.7", "version": 1,
               "metadata": {"component": {"type": "container", "name": "opsforge-ci-web:verify"}},
               "components": [{"type": "library", "name": "busybox", "version": "1", "purl": "pkg:apk/alpine/busybox@1"}]}
        validate_sbom(bom)
        for change in ({"components": []}, {"components": [{"name": "lib"}]},
                       {"metadata": {"component": {"type": "application", "name": "wrong"}}}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                validate_sbom(dict(copy.deepcopy(bom), **change))

    def test_secret_summary_requires_valid_evidence(self):
        clean = {"SchemaVersion": 2, "ArtifactType": "filesystem", "ArtifactName": "tracked",
                 "ReportID": "fixture", "CreatedAt": "2026-01-02T03:04:05Z"}
        self.assertEqual(count_secrets(clean), 0)
        finding = {"Class": "secret", "Target": "fixture.env", "Secrets": [{"RuleID": "fixture-rule", "Match": "fixture"}]}
        self.assertEqual(count_secrets(dict(clean, Results=[finding])), 1)
        for bad in ({"SchemaVersion": 2}, dict(clean, Results=None), dict(clean, Results=[dict(finding, Secrets=[{}])])):
            with self.assertRaises(ValueError):
                count_secrets(bad)


if __name__ == "__main__":
    unittest.main()

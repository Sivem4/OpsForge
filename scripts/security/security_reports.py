"""Validate Trivy evidence before applying the release vulnerability policy."""

import argparse
import json
import re
import sys
from pathlib import Path


SEVERITIES = {"UNKNOWN", "LOW", "MEDIUM", "HIGH", "CRITICAL"}


def load(path):
    def unique_fields(pairs):
        data = dict(pairs)
        if len(data) != len(pairs):
            raise ValueError("Duplicate JSON fields.")
        return data

    return json.loads(Path(path).read_text(encoding="utf-8"), object_pairs_hook=unique_fields)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def text(value):
    return isinstance(value, str) and bool(value.strip())


def lock_inventory(lock):
    if lock.get("lockfileVersion") == 3:
        entries = lock["packages"]
        require(isinstance(entries, dict) and "" in entries, "Invalid npm lock inventory.")
        return "npm", {
            (entry.get("name", name.rsplit("node_modules/", 1)[-1]), entry["version"])
            for name, entry in entries.items() if name
        }
    require(lock.get("version") in {1, 2}, "Unsupported dependency lock version.")
    return "nuget", {
        (name.lower(), entry["resolved"])
        for framework in lock["dependencies"].values()
        for name, entry in framework.items() if entry.get("type") != "Project"
    }


def count_blockers(report, lock=None):
    source = lock is not None
    require(report.get("SchemaVersion") == 2, "Unsupported Trivy report schema.")
    require(report.get("ArtifactType") == ("filesystem" if source else "container_image"), "Unexpected scan artifact type.")
    results = report.get("Results")
    require(isinstance(results, list) and results, "Missing Trivy results.")
    if source:
        ecosystem, expected = lock_inventory(lock)
        require(expected and all(text(name) and text(version) for name, version in expected),
                "Empty or invalid dependency lock inventory.")
    checked = set()
    os_inventory = False
    count = 0
    for result in results:
        require(isinstance(result, dict) and text(result.get("Target")), "Missing scan target.")
        vulnerabilities = result.get("Vulnerabilities", [])
        require(isinstance(vulnerabilities, list), "Invalid vulnerability list.")
        for item in vulnerabilities:
            require(isinstance(item, dict) and text(item.get("VulnerabilityID"))
                    and item.get("Severity") in SEVERITIES, "Invalid vulnerability record.")
            fixed = item.get("FixedVersion", "")
            require(fixed == "" or text(fixed), "Invalid fixed version.")
            if item["Severity"] == "CRITICAL" or (item["Severity"] == "HIGH" and fixed):
                count += 1
        if source and result.get("Type") == ecosystem:
            require(result.get("Class") == "lang-pkgs", "Invalid locked dependency analysis class.")
            normalize = str.lower if ecosystem == "nuget" else str
        elif not source and result.get("Class") == "os-pkgs" and text(result.get("Type")):
            normalize = str
        else:
            continue
        packages = result.get("Packages")
        require(isinstance(packages, list) and packages, "Missing package inventory.")
        for package in packages:
            require(isinstance(package, dict) and text(package.get("Name")) and text(package.get("Version")),
                    "Invalid package inventory record.")
            checked.add((normalize(package["Name"]), package["Version"]))
        os_inventory = os_inventory or not source
    if source:
        require(checked == expected,
                f"Locked package coverage mismatch ({len(expected - checked)} missing, {len(checked - expected)} unexpected).")
    else:
        require(os_inventory, "Missing OS package inventory.")
    return count


def validate_sbom(bom):
    require(bom.get("bomFormat") == "CycloneDX" and bom.get("specVersion") in {"1.4", "1.5", "1.6", "1.7"}
            and type(bom.get("version")) is int and bom["version"] > 0, "Invalid CycloneDX envelope.")
    component = bom["metadata"]["component"]
    require(component.get("type") == "container" and text(component.get("name")), "Missing image SBOM subject.")
    packages = bom.get("components")
    require(isinstance(packages, list) and packages, "Missing image SBOM inventory.")
    require(all(isinstance(pkg, dict) and text(pkg.get("type")) and text(pkg.get("name")) for pkg in packages),
            "Invalid SBOM component.")
    require(any(re.match(r"^pkg:(apk|deb)/", str(pkg.get("purl", ""))) and text(pkg.get("version"))
                for pkg in packages), "Missing Debian or Alpine runtime packages.")


def count_secrets(report):
    require(report.get("SchemaVersion") == 2 and report.get("ArtifactType") == "filesystem"
            and text(report.get("ArtifactName")) and text(report.get("ReportID")) and text(report.get("CreatedAt")),
            "Incomplete secret report envelope.")
    # A clean Trivy secret-only scan can omit Results entirely.
    results = report.get("Results", [])
    require(isinstance(results, list), "Invalid secret scan results.")
    count = 0
    for result in results:
        require(isinstance(result, dict) and result.get("Class") == "secret" and text(result.get("Target")),
                "Invalid secret scan target.")
        findings = result.get("Secrets")
        require(isinstance(findings, list) and findings and all(
            isinstance(item, dict) and text(item.get("RuleID")) for item in findings), "Invalid secret findings.")
        count += len(findings)
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("kind", choices=("image", "lock", "sbom", "secret"))
    parser.add_argument("report")
    parser.add_argument("--lock")
    args = parser.parse_args()
    try:
        report = load(args.report)
        if args.kind == "sbom":
            validate_sbom(report)
        elif args.kind == "secret":
            print(count_secrets(report))
        else:
            require(args.kind != "lock" or args.lock, "Missing dependency lock.")
            print(count_blockers(report, load(args.lock) if args.kind == "lock" else None))
    except (OSError, ValueError, TypeError, AttributeError, KeyError) as error:
        # Do not echo scanner payloads, especially raw secret matches.
        if type(error) is ValueError:
            print(str(error), file=sys.stderr)
        else:
            print("Malformed or unreadable security evidence.", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())

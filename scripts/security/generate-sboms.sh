#!/usr/bin/env bash
set -euo pipefail

evidence=$1
mkdir -p "$evidence"
for role in api web migrate; do
  trivy image --image-src docker --platform linux/amd64 --format cyclonedx \
    --timeout 5m --output "$evidence/$role.cdx.json" "opsforge-ci-$role:verify"
  python3 scripts/security/security_reports.py sbom "$evidence/$role.cdx.json"
done

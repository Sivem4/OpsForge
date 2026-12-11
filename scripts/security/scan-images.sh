#!/usr/bin/env bash
set -euo pipefail

source_mode=$1
reports=$2
shift 2
[[ "$source_mode" == docker || "$source_mode" == remote ]]
[[ "$#" == 3 ]]
mkdir -p "$reports"
cache=$(mktemp -d)
trap 'rm -rf -- "$cache"' EXIT

blocked=0
failed=0
roles=(api web migrate)
references=("$@")
for i in "${!roles[@]}"; do
  role=${roles[i]}
  reference=${references[i]}
  if [[ "$source_mode" == remote && ! "$reference" =~ ^ghcr\.io/[a-z0-9][a-z0-9-]*/opsforge-$role@sha256:[0-9a-f]{64}$ ]]; then
    echo "::error::The $role registry reference does not select an exact OpsForge digest."
    failed=1
    continue
  fi
  report="$reports/$role.json"
  if ! trivy --cache-dir "$cache" image --image-src "$source_mode" --platform linux/amd64 \
    --scanners vuln --ignorefile '' --format json --list-all-pkgs=true --output "$report" \
    --timeout 5m --exit-code 0 "$reference"; then
    echo "::error::Trivy did not complete the $role scan."
    failed=1
    continue
  fi
  if ! count=$(python3 scripts/security/security_reports.py image "$report"); then
    echo "::error::Invalid vulnerability evidence for $role."
    failed=1
    continue
  fi
  printf '%s: %s blocking vulnerabilities\n' "$role" "$count"
  if [[ "$count" != 0 ]]; then
    echo "::error::$role has $count policy-blocking vulnerabilities. See $role.json."
    blocked=1
  fi
done

if (( failed )); then exit 2; fi
exit "$blocked"

#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"
reports=$1
mkdir -p "$reports"
scratch=$(mktemp -d)
chmod 700 "$scratch"
trap 'rm -rf -- "$scratch"' EXIT

blocked=0
failed=0
for role in api tests web; do
  case "$role" in
    api) lock=src/OpsForge.Api/packages.lock.json ;;
    tests) lock=tests/OpsForge.Api.Tests/packages.lock.json ;;
    web) lock=src/OpsForge.Web/package-lock.json ;;
  esac
  report="$reports/$role.json"
  mkdir "$scratch/$role"
  if ! cp -- "$lock" "$scratch/$role/"; then
    echo "::error::Missing $role dependency lockfile."
    failed=1
    continue
  fi
  if ! trivy --cache-dir "$scratch/cache" fs --scanners vuln --ignorefile '' --include-dev-deps \
    --list-all-pkgs=true --format json --output "$report" --timeout 5m --exit-code 0 "$scratch/$role"; then
    echo "::error::Trivy did not complete the $role lockfile scan."
    failed=1
    continue
  fi
  if ! count=$(python3 scripts/security/security_reports.py lock "$report" --lock "$lock"); then
    echo "::error::Invalid or incomplete $role lockfile evidence."
    failed=1
    continue
  fi
  printf '%s: %s blocking dependency vulnerabilities\n' "$role" "$count"
  if [[ "$count" != 0 ]]; then
    echo "::error::$role has $count policy-blocking dependency vulnerabilities."
    blocked=1
  fi
done

# Snapshot only tracked files. Refuse symlinks and submodules instead of following them.
mkdir "$scratch/tracked"
if ! python3 - "$scratch/tracked" <<'PY'
import shutil
import subprocess
import sys
from pathlib import Path

target = Path(sys.argv[1])
for entry in subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0"):
    if not entry:
        continue
    path = Path(entry)
    if not path.is_file() or path.absolute() != path.resolve():
        sys.exit("Tracked secret scan input must be a regular repository file.")
    destination = target / path
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(path, destination)
PY
then
  echo '::error::Unable to create the tracked secret scan snapshot.'
  exit 2
fi

# Keep scanner output and raw matches out of the workflow log and artifacts.
printf '{}\n' > "$scratch/default-only.yaml"
if ! trivy --cache-dir "$scratch/cache" fs --scanners secret --ignorefile '' --list-all-pkgs=false \
  --secret-config "$scratch/default-only.yaml" --format json --output "$scratch/secrets.json" \
  --timeout 5m --exit-code 0 "$scratch/tracked" >"$scratch/secret.log" 2>&1 ||
  ! count=$(python3 scripts/security/security_reports.py secret "$scratch/secrets.json" 2>/dev/null); then
  echo '::error::Tracked secret scan did not produce valid evidence.'
  failed=1
else
  printf '{"schemaVersion":1,"secretFindings":%s}\n' "$count" > "$reports/secret-summary.json"
  if [[ "$count" != 0 ]]; then
    echo "::error::Tracked secret scan found $count matches. Review privately."
    blocked=1
  fi
fi

if (( failed )); then exit 2; fi
exit "$blocked"

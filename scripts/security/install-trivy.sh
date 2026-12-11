#!/usr/bin/env bash
set -euo pipefail

directory="${RUNNER_TEMP:?}/opsforge-trivy"
mkdir -p "$directory"
curl --fail --silent --show-error --location --retry 3 --max-time 180 \
  https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz \
  --output "$directory/trivy.tar.gz"
printf '%s  %s\n' c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6 "$directory/trivy.tar.gz" \
  | sha256sum --check
tar -xzf "$directory/trivy.tar.gz" -C "$directory" trivy
echo "$directory" >> "${GITHUB_PATH:?}"

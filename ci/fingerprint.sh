#!/bin/bash
# Prints a short hash of what a server would receive: every package, and this repository's files.
# Two builds of the same content have different digests, but the same fingerprint.
#   ci/fingerprint.sh localhost/telemetry-collector
set -euo pipefail

image=${1:?usage: ci/fingerprint.sh <image>}
cd "$(dirname "$0")/.."
packages=$(podman run --rm "$image" rpm -qa --qf '%{NEVRA} %{SHA256HEADER}\n' | LC_ALL=C sort)
[ "$(wc -l <<<"$packages")" -gt 100 ] || { echo "no package list from $image" >&2; exit 1; }
{ echo "$packages"; git ls-tree -r HEAD -- Containerfile rootfs; } | sha256sum | cut -c1-16

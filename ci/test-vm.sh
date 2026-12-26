#!/bin/bash
# Boots an image in a throwaway VM and runs ci/smoke-test.sh in it. Needs KVM and bcvk.
#   ci/test-vm.sh localhost/telemetry-collector
set -euo pipefail

image=${1:?usage: ci/test-vm.sh <image>}
here=$(cd "$(dirname "$0")" && pwd)
name=telemetry-collector-test-$$
logs=$(mktemp -d)

cleanup() {
	status=$?
	if [ "$status" != 0 ]; then
		echo "--- the VM's console"
		tail -n 80 "$logs/console.txt" 2>/dev/null || podman logs --tail 80 "$name" || true
	fi
	podman rm -f "$name" >/dev/null 2>&1 || true
	rm -rf "$logs"
}
trap cleanup EXIT

bcvk ephemeral run -d --rm -K --name "$name" --memory 2G --vcpus 2 \
	--systemd-units "$here/units" --log-dir="console=$logs" "$image" >/dev/null

deadline=$((SECONDS + 240))
until timeout 20 bcvk ephemeral ssh "$name" -- true 2>/dev/null; do
	[ "$SECONDS" -lt "$deadline" ] || { echo "no SSH after 4 minutes" >&2; exit 1; }
	sleep 3
done
timeout 300 bcvk ephemeral ssh "$name" -- "$(cat "$here/smoke-test.sh")"

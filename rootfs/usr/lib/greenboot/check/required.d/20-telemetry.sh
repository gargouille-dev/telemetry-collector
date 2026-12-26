#!/bin/bash
# As 10-ssh.sh, for what receives the events.
set -euo pipefail

systemctl is-active nftables.service

# A container is "active" as soon as it starts, even if it stops on a bad configuration right
# after. So: Caddy listens, and the collector answers it.
works='nc -z 127.0.0.1 443 && wget -qO- --header "Content-Type: application/json" \
	--post-data "{}" http://collector:4318/v1/logs'
for _ in $(seq 15); do
	timeout 5 podman exec caddy sh -c "$works" && exit 0
	sleep 2
done
exit 1

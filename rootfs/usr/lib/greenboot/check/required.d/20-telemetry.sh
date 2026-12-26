#!/bin/bash
# As 10-ssh.sh, for what receives the events.
set -euo pipefail

systemctl is-active nftables.service collector.service caddy.service

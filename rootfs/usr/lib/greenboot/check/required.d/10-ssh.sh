#!/bin/bash
# An upgrade is kept only if this passes. Otherwise greenboot retries the boot, then returns to the
# previous image.
set -euo pipefail

systemctl is-active sshd.service

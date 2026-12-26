#!/bin/bash
# Erase a disk and install this image on it. Runs inside the image's container: see docs/install.md.
# The layout is the one `bootc install to-disk` makes. Doing it by hand is what allows an XFS that
# the rescue system's older kernel can mount.
set -euo pipefail

disk=${1:?usage: install-disk.sh /dev/<disk>}
if lsblk -nro MOUNTPOINTS "$disk" | grep -q .; then
	echo "$disk is in use" >&2
	exit 1
fi

wipefs -aq "$disk"?* "$disk"
sfdisk -q --label gpt "$disk" <<-EOF
	size=1MiB, type=21686148-6449-6E6F-744E-656564454649, name="BIOS-BOOT"
	size=512MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI-SYSTEM"
	type=4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709, name="root"
EOF
for _ in $(seq 20); do [ -b "${disk}3" ] && break; sleep 0.5; done
mkfs.vfat -n EFI-SYSTEM "${disk}2" >/dev/null
mkfs.xfs -q -f -L root -c options=/usr/share/xfsprogs/mkfs/lts_6.1.conf "${disk}3"

target=/run/target
mkdir -p "$target"
mount "${disk}3" "$target"
mkdir -p "$target/boot/efi"
mount "${disk}2" "$target/boot/efi"

bootc install to-filesystem --enforce-container-sigpolicy \
	--target-imgref ghcr.io/gargouille-dev/telemetry-collector:latest \
	--karg console=tty1 --karg console=ttyS0,115200n8 \
	"$target"

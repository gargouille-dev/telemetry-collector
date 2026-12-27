# The whole server as one image: Fedora bootc. Build from the repository's root:
#   podman build --pull=newer -t localhost/telemetry-collector .
# The base is a floating tag, not a digest: Fedora rebuilds it daily and deletes old digests
# within days, so a pinned one soon stops building.
FROM quay.io/fedora/fedora-bootc:46

# Security updates published after the base was built. greenboot rolls back a bad upgrade.
# avahi would answer mDNS to the internet.
# What dnf leaves in /var would be copied once, at install, and never updated: it is removed.
RUN dnf -y upgrade --refresh --advisory-severities=critical,important \
 && dnf -y install greenboot jq nftables tailscale \
 && dnf -y remove avahi \
 && dnf clean all \
 && rm -rf /var/cache/* /var/lib/dnf /var/lib/tailscale /var/log/dnf5.log /run/dnf /run/selinux-policy

COPY rootfs/ /

# git keeps only the executable bit; sudo and sshd want their files closed to others' writes.
# `sshd -t` needs a host key: a throwaway one, as each server generates its own on first boot.
RUN chmod 0440 /etc/sudoers.d/gardien && visudo -c \
 && chmod 0600 /etc/ssh/sshd_config.d/10-strict.conf \
 && chmod 0644 /usr/share/ssh/authorized_keys/gardien \
 && ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key \
 && sshd -t \
 && rm /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub

# The upgrade timer is already enabled in the base.
RUN systemctl enable greenboot-healthcheck.service nftables.service tailscaled.service \
    podman-image-prune.timer telemetry-send.timer

RUN bootc container lint --fatal-warnings

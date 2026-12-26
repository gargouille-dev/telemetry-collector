# telemetry-collector

The server that receives the telemetry of [Gargouille](https://github.com/gargouille-dev/gargouille),
as one [bootc](https://bootc-dev.github.io/bootc/) image: the operating system and everything it
runs. It is public so that anyone can read what the server does with what it receives.

**It receives nothing yet.** The image has the operating system and SSH access. Whether and how
Gargouille sends telemetry, which would be opt-in, is being decided in
[gargouille-dev/gargouille#1019](https://github.com/gargouille-dev/gargouille/issues/1019).

## SSH

Only `gardien` can log in, with the key in
[`rootfs/usr/share/ssh/authorized_keys/gardien`](rootfs/usr/share/ssh/authorized_keys/gardien):

```sh
ssh gardien@<server>
```

- No passwords, no root login, and keys added to a home directory are ignored.
- Ed25519 keys and post-quantum key exchange only, so the client needs OpenSSH 8.5 or later.
- No port, agent or X11 forwarding.
- `gardien` has `sudo` without a password: whoever holds the key controls the server.

The settings are in
[`10-strict.conf`](rootfs/etc/ssh/sshd_config.d/10-strict.conf). Changing the key means building a
new image, so before losing the old one, keep access to the provider's console.

## The published image

`main` is built every day, to pick up Fedora's updates, and published to
`ghcr.io/gargouille-dev/telemetry-collector`.

- **Signed with our key:** the server accepts no other image
  ([`policy.json`](rootfs/etc/containers/policy.json)). bootc cannot check GitHub's attestations yet
  ([#11](https://github.com/gargouille-dev/telemetry-collector/issues/11)).
- **Attested by GitHub:** anyone can check that it was built from this repository:

```sh
gh attestation verify oci://ghcr.io/gargouille-dev/telemetry-collector:latest \
  --repo gargouille-dev/telemetry-collector
```

To install it on a server, see [docs/install.md](docs/install.md).

## Build and test

```sh
podman build --pull=newer -t localhost/telemetry-collector .
bcvk ephemeral run-ssh --systemd-units "$PWD/ci/units" localhost/telemetry-collector -- "$(cat ci/smoke-test.sh)"
```

The test needs KVM and [bcvk](https://github.com/bootc-dev/bcvk). It boots the image in a throwaway
VM and checks that the system is healthy, that only sshd listens, and that SSH refuses everything
but the admin's key. CI runs it on every pull request. bcvk boots its VMs without SELinux, so the test
does not cover what SELinux would refuse on the server.

## License

[GPL-3.0](LICENSE)

# telemetry-collector

The server that receives the telemetry of [Gargouille](https://github.com/gargouille-dev/gargouille),
as one [bootc](https://bootc-dev.github.io/bootc/) image: the operating system and everything it
runs. It is public so that anyone can read what the server does with what it receives.

Whether and how Gargouille sends telemetry, which would be opt-in, is being decided in
[gargouille-dev/gargouille#1019](https://github.com/gargouille-dev/gargouille/issues/1019).

To install it on a server, see [docs/install.md](docs/install.md).

## What it keeps

One line per event, with only the fields listed in
[`collector.yaml`](rootfs/usr/share/telemetry/collector.yaml). For now that is a single test event.
Anything else a client sends is dropped, and its address is never written.

Every hour, the events are sent to private storage over [Tailscale](https://tailscale.com), and
removed from this server. When the storage does not answer, they are kept for 3 days.

## Build and test

```sh
podman build --pull=newer -t localhost/telemetry-collector .
bcvk ephemeral run-ssh --systemd-units "$PWD/ci/units" localhost/telemetry-collector -- "$(cat ci/smoke-test.sh)"
```

The test needs KVM and [bcvk](https://github.com/bootc-dev/bcvk). It boots the image in a throwaway
VM and checks that the system is healthy, that only the known events are written, and that SSH
refuses everything but the admin's key. CI runs it on every pull request. bcvk boots its VMs without
SELinux, so the test does not cover what SELinux would refuse on the server.

## License

[GPL-3.0](LICENSE)

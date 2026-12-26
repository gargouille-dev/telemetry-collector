# Install on a VPS

For a VPS at OVH that boots with BIOS, from its rescue mode (Debian 12). **It erases the server.**

1. On your machine, check that the published image was built from this repository, and note its
   digest (`sha256:…`). The rescue system cannot check our signature, so it pulls this exact digest.

   ```sh
   gh attestation verify oci://ghcr.io/gargouille-dev/telemetry-collector:latest \
     --repo gargouille-dev/telemetry-collector
   ```

2. Start the VPS in rescue mode from OVH's panel, and copy the install script to it:

   ```sh
   scp tools/install-disk.sh root@<server>:/run/
   ssh root@<server>
   ```

3. On the rescue system, pull the image into memory, as its disk is too small:

   ```sh
   mkdir -p /var/lib/containers
   mount -t tmpfs -o size=6G tmpfs /var/lib/containers
   mkdir /var/lib/containers/tmp
   export TMPDIR=/var/lib/containers/tmp
   apt-get update && apt-get install -y --no-install-recommends podman crun
   image=ghcr.io/gargouille-dev/telemetry-collector@sha256:<digest>
   podman pull "$image"
   ```

4. Find the server's disk with `lsblk`: the large one, with nothing mounted. Install on it:

   ```sh
   podman --cgroup-manager=cgroupfs run --rm --privileged --pid=host --network=host \
     -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
     -v /run/install-disk.sh:/install-disk.sh:ro --security-opt label=disable \
     "$image" bash /install-disk.sh /dev/<disk>
   ```

   It ends with `Installation complete!`.

5. In OVH's panel, switch back to normal boot. The server has a new SSH host key. Log in, and check
   that the system is healthy and can upgrade:

   ```sh
   ssh-keygen -R <server>
   ssh gardien@<server>
   systemctl is-system-running
   sudo bootc upgrade --check
   ```

If SSH does not answer after the restart, use the provider's KVM console.

OVH configures IPv6 by hand in its own image, so the server has IPv4 only.

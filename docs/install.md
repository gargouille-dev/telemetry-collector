# Install on a VPS

From a new Fedora server at OVH, with the clone of this repository on your machine. **It erases the
server**; the way back is to reinstall Fedora from the provider's panel.

1. Give the server this image's signature policy, then pull the image. A wrong signature stops here.

   ```sh
   tar -C rootfs -c etc/containers etc/pki/containers | ssh fedora@<server> sudo tar -C / --no-same-owner -x
   ssh fedora@<server>
   sudo podman pull ghcr.io/gargouille-dev/telemetry-collector:latest
   ```

2. Install it over Fedora:

   ```sh
   sudo podman run --rm --privileged --pid=host \
     -v /dev:/dev -v /var/lib/containers:/var/lib/containers -v /:/target \
     --security-opt label=type:unconfined_t \
     ghcr.io/gargouille-dev/telemetry-collector:latest \
     bootc install to-existing-root --acknowledge-destructive --enforce-container-sigpolicy \
       --karg console=tty1 --karg console=ttyS0,115200n8
   ```

3. Keep the server's SSH host key, so that your machine still recognises it, and reboot:

   ```sh
   sudo sh -c 'cp -p --preserve=context /etc/ssh/ssh_host_ed25519_key* /ostree/deploy/default/deploy/*.0/etc/ssh/'
   sudo reboot
   ```

4. Log in with the new account, and check that the system is healthy and can upgrade:

   ```sh
   ssh gardien@<server>
   systemctl is-system-running
   sudo bootc upgrade --check
   ```

If SSH does not answer after the reboot, use the provider's KVM console.

OVH configures IPv6 by hand in its own image, so the server has IPv4 only.

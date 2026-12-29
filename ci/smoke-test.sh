#!/bin/bash
# Runs as root inside the VM (see README.md): the system is healthy, only the known events are
# written, and SSH accepts the admin's key and nothing else.
set -uo pipefail

failures=0
check() {
	local description=$1
	shift
	if "$@" >/dev/null 2>&1; then
		echo "ok   $description"
	else
		echo "FAIL $description"
		failures=$((failures + 1))
	fi
}

# --- the system ---------------------------------------------------------------------------------
state=$(timeout 60 systemctl is-system-running --wait)
echo "system state: ${state:-timeout}"
systemctl list-units --failed --no-legend --plain
check "system running, no failed unit" test "$state" = running
# The configuration only: bcvk boots every VM with selinux=0, so nothing here runs under SELinux.
check "SELinux set to enforcing" grep -qx SELINUX=enforcing /etc/selinux/config
check "gardien has no password" sh -c "passwd -S gardien | grep -qE '^gardien (L|LK) '"
check "root has no password" sh -c "passwd -S root | grep -qE '^root (L|LK) '"
# Listening outside loopback: sshd, Podman's DNS on its own networks, and Tailscale, whose ports the
# firewall keeps closed: its own, and random ones it opens for a moment to probe the network.
# Podman forwards Caddy's ports, so they do not show up here.
listeners=$(ss -Hltunp | awk '$5 !~ /^(127\.|\[::1\])/ && $5 !~ /%lo:/')
only_expected() {
	! grep -vE '^tcp .*"sshd"' <<<"$listeners" | grep -vE '^udp .*:(68|546) ' |
		grep -vE ' (10\.89\.[0-9.]+|\[fd[0-9a-f:]+\]):53 .*"aardvark-dns"' | grep -vE '^udp .*"tailscaled"'
}
echo "$listeners"
check "only sshd, Podman's DNS and Tailscale listen outside loopback" only_expected

# --- updates --------------------------------------------------------------------------------------
policy() { podman image trust show | grep -qE "$1"; }
podman image trust show
check "images: refused unless listed" policy 'default +reject'
check "images: ours must be signed" policy 'ghcr.io/gargouille-dev/telemetry-collector +sigstoreSigned'
unlisted=$(skopeo copy docker://quay.io/fedora/fedora-minimal:45 "dir:$(mktemp -d)" 2>&1)
echo "$unlisted"
check "images: an unlisted image is refused" grep -q "rejected by policy" <<<"$unlisted"

# The VM has no boot loader: a real rollback cannot be tested here, only that its parts are in place.
timer=bootc-fetch-apply-updates.timer
systemctl show -p TimersCalendar -p TimersMonotonic -p RandomizedDelayUSec "$timer"
check "upgrades: the timer is enabled" systemctl is-enabled "$timer"
check "upgrades: every night at 03:00 UTC" \
	sh -c "systemctl show -P TimersCalendar $timer | grep -qF 'OnCalendar=*-*-* 03:00:00 UTC ;'"
check "upgrades: at no other time" test -z "$(systemctl show -P TimersMonotonic "$timer")"
for unit in greenboot-healthcheck greenboot-set-rollback-trigger; do
	check "rollback: $unit is enabled" systemctl is-enabled "$unit.service"
done
check "rollback: the trigger runs at shutdown" \
	sh -c "systemctl show -P Conflicts greenboot-set-rollback-trigger.service | grep -qw final.target"
check "rollback: the health check passes" /usr/lib/greenboot/check/required.d/10-ssh.sh
check "rollback: /boot is not automounted" \
	grep -qF '"systemd.gpt_auto=0"' /usr/lib/bootc/kargs.d/10-no-gpt-auto.toml
check "install: XFS by default" \
	sh -c "bootc install print-configuration | grep -q '\"root-fs-type\":\"xfs\"'"

# --- receiving events -----------------------------------------------------------------------------
# A client on its own network, so that its requests go through the firewall.
ip netns add client
ip link add client0 type veth peer name eth0 netns client
ip address add 192.0.2.1/24 dev client0 && ip link set client0 up
ip -n client address add 192.0.2.2/24 dev eth0 && ip -n client link set eth0 up
ip address add 2001:db8::1/64 dev client0 nodad
for i in 2 3; do ip -n client address add 2001:db8::$i/64 dev eth0 nodad; done
client() { ip netns exec client "$@"; }
# Prints the HTTP status. CI's Caddy makes its own certificate, hence -k.
send() {
	client curl -sk -m 10 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
		--resolve telemetry.gargouille.dev:443:192.0.2.1 "$@"
}
logs=https://telemetry.gargouille.dev/v1/logs
status() { local want=$1; shift; [ "$(send "$@")" = "$want" ]; }
# Every field a client could hide something in says SECRET.
event() {
	cat <<-EOF
		{"resourceLogs": [{"schemaUrl": "SECRET", "resource": {
		  "attributes": [{"key": "service.version", "value": {"stringValue": "$2"}},
		                 {"key": "user", "value": {"stringValue": "SECRET"}}],
		  "entityRefs": [{"type": "SECRET", "idKeys": ["user"]}]},
		 "scopeLogs": [{"schemaUrl": "SECRET", "scope": {"name": "SECRET", "version": "SECRET"},
		  "logRecords": [{"timeUnixNano": "1798300000000000000", "eventName": "$1",
		   "severityText": "SECRET", "body": {"stringValue": "SECRET"},
		   "attributes": [{"key": "user", "value": {"stringValue": "SECRET"}}]}]}]}]}
	EOF
}
events=/var/lib/telemetry/events.jsonl
check "health check: passes" /usr/lib/greenboot/check/required.d/20-telemetry.sh
# A configuration the collector refuses, just after a start: systemd still says "active" then.
echo 'receivers: broken' >/run/broken.yaml
mount --bind /run/broken.yaml /usr/share/telemetry/collector.yaml
systemctl restart collector.service
broken_is_seen() { ! /usr/lib/greenboot/check/required.d/20-telemetry.sh; }
check "health check: fails when the collector does not work" broken_is_seen
umount /usr/share/telemetry/collector.yaml
systemctl restart collector.service
check "health check: passes again" /usr/lib/greenboot/check/required.d/20-telemetry.sh
check "events: a known event is accepted" status 200 -d "$(event gargouille.test 1.2.3)" "$logs"
send -d "$(event gargouille.unknown 1.2.3)" "$logs"
send -d "$(event gargouille.test SECRET)" "$logs"
sleep 2
cat "$events"
# The only line, with the server's time: the event itself says 15:46:40.
expected='^\{"event":"gargouille.test","time":"'$(date -u +%F)'T[0-9:]{8}Z","version":"1.2.3"\}$'
only_known() { [ "$(wc -l <"$events")" = 1 ] && grep -qE "$expected" "$events" && ! grep -q 15:46:40 "$events"; }
check "events: only the known one is written, with the listed fields only" \
	only_known
head -c 70000 /dev/zero | tr '\0' ' ' >/tmp/big
gzip -k /tmp/big
check "events: a body over 64 KB is refused" status 413 --data-binary @/tmp/big "$logs"
check "events: also when it is compressed" \
	status 400 -H 'Content-Encoding: gzip' --data-binary @/tmp/big.gz "$logs"
check "events: other paths are not served" status 404 -d '{}' https://telemetry.gargouille.dev/v1/traces
one_each() {
	[ "$(client curl -sk -m 10 -w '%{num_connects} ' -d '{}' -H 'Content-Type: application/json' \
		--resolve telemetry.gargouille.dev:443:192.0.2.1 -o /dev/null -o /dev/null "$logs" "$logs")" = '1 1 ' ]
}
check "events: one request per connection" one_each
during_restart() {
	systemctl restart collector.service &
	sleep 0.2
	status 200 -d '{}' "$logs"
	local result=$?
	wait $!
	return "$result"
}
check "events: accepted while the collector restarts" during_restart
over_ipv6() {
	[ "$(client curl -sk -m 10 -o /dev/null -w '%{http_code}' -d '{}' -H 'Content-Type: application/json' \
		--resolve 'telemetry.gargouille.dev:443:[2001:db8::1]' "$logs")" = 200 ]
}
check "events: accepted over IPv6" over_ipv6
systemctl stop collector.service
check "events: an error reaches the client" status 502 -d '{}' "$logs"
systemctl start collector.service
service_logs() { journalctl -b --no-pager -u caddy.service -u collector.service; }
check "events: the services do log" sh -c "journalctl -b -u caddy.service | grep -q 'serving initial configuration'"
no_address() { ! service_logs | grep -F -e 192.0.2.2 -e 2001:db8::; }
check "events: no client address in the logs, even after an error" no_address
caddy=$(podman inspect --format '{{.ImageName}}' caddy)
way_out() { podman run --rm --network "$1" --entrypoint nc "$caddy" -z -w 3 1.1.1.1 443; }
check "network: Caddy's has a way out" way_out systemd-public
systemctl start podman-image-prune.service
check "images: the ones in use are kept" sh -c "[ \$(podman images -q | wc -l) = 2 ]"
check "images: the unused ones are removed every week" systemctl is-enabled podman-image-prune.timer
no_way_out() { ! way_out systemd-telemetry; }
check "network: the collector's has none" no_way_out
flood() {
	for _ in $(seq 80); do
		client curl -s -m 1 -o /dev/null http://192.0.2.1/ || return 0
	done
	return 1
}
check "firewall: a flood from one address is cut off" flood
# Two addresses of the same /64, which one client can have: they share one limit.
# It lets one more through every 2 seconds, which the second address may get: not three in a row.
flood_ipv6() {
	for _ in $(seq 80); do
		client curl -s -m 1 -o /dev/null --interface 2001:db8::2 'http://[2001:db8::1]/' && continue
		for _ in 1 2 3; do
			client curl -s -m 1 -o /dev/null --interface 2001:db8::3 'http://[2001:db8::1]/' || return 0
		done
		return 1
	done
	return 1
}
check "firewall: over IPv6 too, whatever the address in its network" flood_ipv6
check "firewall: SSH stays open to it" client timeout 3 bash -c 'read -r banner </dev/tcp/192.0.2.1/22'
systemctl start systemd-tmpfiles-clean.service
check "files: the one being written is kept" test -s "$events"
touch -d '4 days ago' /var/lib/telemetry/events-old.jsonl
touch -d '2 days ago' /var/lib/telemetry/events-recent.jsonl
systemd-tmpfiles --clean
check "files: removed after 3 days" test ! -e /var/lib/telemetry/events-old.jsonl
check "files: kept until then" test -e /var/lib/telemetry/events-recent.jsonl

# --- sending to storage ----------------------------------------------------------------------------
# The storage is a collector on the client's side, reachable through a stand-in for Tailscale's
# interface, and through an ordinary one.
check "tailscale: running, not logged in" sh -c "tailscale status --json | jq -e '.BackendState == \"NeedsLogin\"'"
systemctl stop tailscaled.service
ip link delete tailscale0 2>/dev/null
ip link add tailscale0 type veth peer name eth1 netns client
ip address add 100.64.0.1/24 dev tailscale0 && ip link set tailscale0 up
ip -n client address add 100.64.0.2/24 dev eth1 && ip -n client link set eth1 up
ip -n client link set lo up
mkdir -m 0777 /run/storage
cat >/run/storage.yaml <<-EOF
	receivers: {otlp: {protocols: {http: {endpoint: "0.0.0.0:4318"}}}}
	exporters: {file: {path: /storage/received.json, append: true, flush_interval: 100ms}}
	service: {pipelines: {logs: {receivers: [otlp], exporters: [file]}}}
EOF
rm -f /var/lib/telemetry/events-*.jsonl
closed() { find /var/lib/telemetry -name 'events-*.jsonl' | wc -l; }
send_to() {
	mkdir -p /etc/telemetry
	echo "STORAGE_URL=http://$1:4318/" >/etc/telemetry/storage.env
	systemctl start telemetry-send.service
}
check "storage: the hourly timer is enabled" systemctl is-enabled telemetry-send.timer
kept_when_off() { send_to 100.64.0.2 && [ "$(closed)" = 1 ]; }
check "storage: off, the events are kept and no unit fails" kept_when_off
podman run -d --name storage --network ns:/run/netns/client -v /run/storage.yaml:/etc/otelcol-contrib/config.yaml:ro \
	-v /run/storage:/storage "$(podman inspect --format '{{.ImageName}}' collector)"
up() { curl -fsS --retry 10 --retry-delay 1 --retry-all-errors -H 'Content-Type: application/json' -d '{}' "http://$1:4318/v1/logs"; }
check "storage: answers on both interfaces" sh -c "$(declare -f up); up 100.64.0.2 && up 192.0.2.2"
only_tailscale() { send_to 192.0.2.2 && [ "$(closed)" = 1 ]; }
check "storage: the sender cannot use another interface" only_tailscale
caddy_reaches() { podman run --rm --network systemd-public --entrypoint nc "$caddy" -z -w 3 "$1" 4318; }
check "storage: Caddy's network reaches it on an ordinary interface" caddy_reaches 192.0.2.2
not_through_tailscale() { ! caddy_reaches 100.64.0.2; }
check "storage: but not through Tailscale" not_through_tailscale
# Lines that are not events, in a file older than the real one.
printf '%s\n' '{}' 123 '{"event":"x","time":"never"}' '{"event":' >/var/lib/telemetry/events-0.jsonl
sent() { send_to 100.64.0.2 &&[ "$(closed)" = 0 ]; }
check "storage: on, the events are sent, then removed" sent
sleep 1
cat /run/storage/received.json
received() {
	jq -se '[.[].resourceLogs[].scopeLogs[].logRecords[]] | length == 1 and
		(.[0].body.stringValue | fromjson | .event == "gargouille.test" and .version == "1.2.3")' /run/storage/received.json
}
check "storage: received the event, once" received
check "events: still accepted afterwards" /usr/lib/greenboot/check/required.d/20-telemetry.sh
no_way_in() { ! client timeout 3 bash -c '</dev/tcp/100.64.0.1/22'; }
check "firewall: nothing comes in through Tailscale" no_way_in
podman rm -f storage >/dev/null
# A storage that gives every request the same answer. Counts the files tried, out of two. A link to
# nothing, first in line, stands for a file the collector has just removed.
tried_with() {
	podman run -d --rm --name storage --network ns:/run/netns/client --entrypoint caddy "$caddy" \
		respond --listen :4318 --status "$1"
	for i in 1 2; do
		echo '{"event":"gargouille.test","time":"2026-12-26T15:46:40Z","version":"1.2.3"}' >"/var/lib/telemetry/events-$i.jsonl"
	done
	ln -sf /run/gone /var/lib/telemetry/events-0.jsonl
	for _ in $(seq 20); do
		curl -s -m 2 -o /dev/null http://100.64.0.2:4318/ && break
		sleep 0.5
	done
	# From a cursor: a time in seconds would also give the lines of the test before.
	local cursor log
	cursor=$(mktemp -u)
	journalctl --sync
	journalctl -n 1 --cursor-file="$cursor"
	send_to 100.64.0.2
	podman stop -t 1 storage
	journalctl --sync
	log=$(journalctl -u telemetry-send.service --cursor-file="$cursor" -o cat)
	[ "$(grep -c "^events-[12].jsonl was $2" <<<"$log")" = "$3" ] &&
		[ -e /var/lib/telemetry/events-1.jsonl ] && [ -e /var/lib/telemetry/events-2.jsonl ]
}
check "storage: a refused file does not hold back the next" tried_with 400 "refused" 2
check "storage: nor does a file that is too large for it" tried_with 413 "refused" 2
check "storage: when it is overloaded, the sender stops and keeps the files" tried_with 429 "not accepted (429)" 1

# --- sshd, as shipped -----------------------------------------------------------------------------
# A second sshd, on another port, with the image's own configuration: CI's exception is hidden, and
# a throwaway key stands in for the admin's, whose private half CI does not have. Both changes
# are seen by this sshd only (its own mount namespace). Penalties are off for it, or the refusals
# below would lock this test out.
t=$(mktemp -d)
port=2222
for key in admin other; do ssh-keygen -q -t ed25519 -N '' -f "$t/$key"; done
ssh-keygen -q -t rsa -b 4096 -N '' -f "$t/rsa"
# The options of the real line, and the test keys: RSA too, so that only its type refuses it.
options=$(cut -d' ' -f1 /usr/share/ssh/authorized_keys/gardien)
for key in admin rsa; do echo "$options $(cat "$t/$key.pub")"; done >"$t/authorized"
chmod 0644 "$t/authorized"
# Keys in home directories, which must be ignored.
install -d -m 0700 -o gardien -g gardien /var/home/gardien/.ssh
install -m 0600 -o gardien -g gardien "$t/other.pub" /var/home/gardien/.ssh/authorized_keys
cat "$t/admin.pub" >>/root/.ssh/authorized_keys

shipped() {
	# shellcheck disable=SC2016 # expanded by the inner shell
	unshare --mount sh -c '
		mount --bind /dev/null /etc/ssh/sshd_config.d/00-ci.conf
		mount --bind "$1" /usr/share/ssh/authorized_keys/gardien
		shift; exec "$@"' sh "$t/authorized" "$@"
}
shipped /usr/sbin/sshd -D -e -p "$port" -o PerSourcePenalties=no 2>"$t/sshd.log" &
sshd=$!
trap 'kill "$sshd" 2>/dev/null; rm -rf "$t"' EXIT
for _ in $(seq 20); do ss -Hltn "sport = :$port" | grep -q . && break; sleep 0.5; done

try() {
	local key=$1 user=$2
	shift 2
	timeout 15 ssh -F none -p "$port" -i "$t/$key" -o IdentitiesOnly=yes -o BatchMode=yes \
		-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$@" "$user@127.0.0.1"
}
# Refused with this message, so a test that fails for another reason does not pass.
refused() {
	local message=$1 out
	shift
	out=$("$@" 2>&1) && return 1
	grep -q "$message" <<<"$out"
}
run() { local command=$1; shift; try "$@" -n -o RemoteCommand="$command"; }

check "ssh: gardien logs in with its key" run true admin gardien
check "ssh: gardien has sudo" run "sudo -n true" admin gardien
check "ssh: root is refused, even with a key" refused "Permission denied (publickey)" run true admin root
check "ssh: a key in the home directory is ignored" refused "Permission denied (publickey)" run true other gardien
check "ssh: an RSA key is refused" refused "Permission denied (publickey)" run true rsa gardien
check "ssh: passwords are not offered" refused "Permission denied (publickey)" \
	run true other gardien -o PreferredAuthentications=password,keyboard-interactive
check "ssh: a key exchange that is not post-quantum is refused" refused "no matching key exchange" \
	run true admin gardien -o KexAlgorithms=curve25519-sha256
check "ssh: other ciphers are refused" refused "no matching cipher" \
	run true admin gardien -o Ciphers=aes256-ctr
check "ssh: other host keys are not offered" refused "no matching host key" \
	run true admin gardien -o HostKeyAlgorithms=rsa-sha2-512,ecdsa-sha2-nistp256
check "ssh: port forwarding is refused" refused "administratively prohibited\|forwarding failed" \
	try admin gardien -W 127.0.0.1:22
check "ssh: remote forwarding is refused" refused "remote port forwarding failed" \
	run true admin gardien -R 0:127.0.0.1:22 -o ExitOnForwardFailure=yes

check "firewall: other ports are closed" \
	sh -c "! ip netns exec client timeout 3 bash -c '</dev/tcp/192.0.2.1/$port'"

shipped /usr/sbin/sshd -T >"$t/effective"
check "ssh: repeated failures are penalised" grep -qi '^persourcepenalties .*authfail' "$t/effective"
check "ssh: only the shipped keys file is read" \
	grep -qix 'authorizedkeysfile /usr/share/ssh/authorized_keys/%u' "$t/effective"
check "ssh: one admin key, Ed25519, without forwarding" \
	sh -c "[ \$(grep -c . /usr/share/ssh/authorized_keys/gardien) = 1 ] && grep -q '^restrict,pty ssh-ed25519 ' /usr/share/ssh/authorized_keys/gardien"

if [ "$failures" -gt 0 ]; then
	echo "--- the tested sshd's log"
	cat "$t/sshd.log"
	echo "$failures failed"
	exit 1
fi
echo "all passed"

#!/usr/bin/env bash
# Install/update Tailscale on the phone and connect it to your tailnet.
#
# - downloads the static arm64 binaries from pkgs.tailscale.com
# - installs them to /data/adb/tailscale and runs tailscaled as root
#   (full TUN networking, every port of the phone reachable on its tailnet IP)
# - installs the Magisk boot script
# - with TAILSCALE_AUTHKEY set (env or ~/.credentials), logs in
#
# Requires: root on the phone (Magisk).

source "$(dirname "$0")/../lib.sh"

connect

TS_DIR=/data/adb/tailscale
TS="$TS_DIR/tailscale --socket=$TS_DIR/tailscaled.sock"
HOSTNAME="${TAILSCALE_HOSTNAME:-motog8power}"
ROUTES="${TAILSCALE_ADVERTISE_ROUTES:-192.168.15.0/24}"
AUTHKEY="${TAILSCALE_AUTH_KEY:-${TAILSCALE_AUTHKEY:-}}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "finding the latest Tailscale arm64 release"
URL="https://pkgs.tailscale.com/stable/$(curl -fsSL https://pkgs.tailscale.com/stable/ | grep -oE 'tailscale_[0-9.]+_arm64\.tgz' | head -1)"
[[ "$URL" == *tgz ]] || die "could not find the arm64 release"
log "downloading $URL"
curl -fsSL -o "$TMP/ts.tgz" "$URL"
tar xzf "$TMP/ts.tgz" -C "$TMP"

adb_dev push "$TMP"/tailscale_*_arm64/tailscaled /data/local/tmp/tailscaled >/dev/null
adb_dev push "$TMP"/tailscale_*_arm64/tailscale /data/local/tmp/tailscale >/dev/null
adb_root "mkdir -p $TS_DIR
  cp /data/local/tmp/tailscale /data/local/tmp/tailscaled $TS_DIR/
  chmod 755 $TS_DIR/tailscale $TS_DIR/tailscaled
  rm /data/local/tmp/tailscale /data/local/tmp/tailscaled"

# process-compose owns tailscaled while it is running; the Magisk boot script
# is only for a phone without process-compose.
if pc_running; then
	remove_boot_scripts 90-tailscale.sh
else
	install_boot_script 90-tailscale.sh <<EOF
#!/system/bin/sh
# Start tailscaled (installed by setup-motog8power)
sleep 8
ip rule del pref 51 2>/dev/null || true
ip rule show | grep -q '^5240:' || ip rule add pref 5240 from all fwmark 0x80000/0xff0000 lookup wlan0
ip rule show | grep -q '^5280:' || ip rule add pref 5280 iif tailscale0 lookup wlan0
$TS_DIR/tailscaled --tun=tailscale0 \\
  --state=$TS_DIR/tailscaled.state \\
  --socket=$TS_DIR/tailscaled.sock \\
  --port=41641 >> $TS_DIR/tailscaled.log 2>&1 &
EOF
fi
log "installed $TS_DIR (supervised by process-compose)"

# Android keeps the default route in a per-network table (wlan0), not main:
# - pref 5240 lets tailscaled's marked underlay sockets reach wlan0 before
#   Tailscale's 5250 unreachable rule without shadowing table 52 at 5270.
# - pref 5280 lets subnet-router packets forwarded from tailscale0 reach wlan0
#   after table 52 (Android's 22000 rule only matches iif lo).
adb_root "ip rule del pref 51 2>/dev/null || true
  ip rule show | grep -q ^5240: || ip rule add pref 5240 from all fwmark 0x80000/0xff0000 lookup wlan0
  ip rule show | grep -q ^5280: || ip rule add pref 5280 iif tailscale0 lookup wlan0" ||
	warn "could not add the routing rules"

if pc_running; then
	pc_restart tailscaled || true
else
	adb_root "pkill -x tailscaled" || true
	sleep 1
	adb_root "$TS_DIR/tailscaled --tun=tailscale0 --state=$TS_DIR/tailscaled.state --socket=$TS_DIR/tailscaled.sock --port=41641 >> $TS_DIR/tailscaled.log 2>&1 &"
fi
sleep 3

if [[ -n "$AUTHKEY" ]]; then
	log "connecting to the tailnet"
	# --accept-dns=false keeps our own AdGuard DNS setup intact
	if ! adb_root "$TS up --auth-key=$AUTHKEY --hostname=$HOSTNAME --accept-dns=false --advertise-routes=$ROUTES --ssh"; then
		warn "tailscale up failed - the auth key may be expired or single-use"
		log "log in interactively with the URL from:"
		log "  adb shell su -c \"$TS status\""
	fi
	# Static binary in /data/adb/tailscale cannot self-update cleanly on Android.
	adb_root "$TS set --auto-update=false" || true
	adb_root "$TS status" | head -5
else
	adb_root "$TS set --auto-update=false" || true
	log "daemon running but not logged in. Then run:"
	log "  TAILSCALE_AUTHKEY=<key> mise run tailscale"
	log "or get the login URL with:"
	log "  adb shell su -c \"$TS up --hostname=$HOSTNAME --accept-dns=false --advertise-routes=$ROUTES\""
fi

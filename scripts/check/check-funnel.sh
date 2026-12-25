#!/usr/bin/env bash
# Check Tailscale Funnel status and port 443 bindings on the phone.

source "$(dirname "$0")/../lib.sh"

TS_DIR=/data/adb/tailscale
TS="$TS_DIR/tailscale --socket=$TS_DIR/tailscaled.sock"

connect

log "Tailscale Funnel status"
adb_root "$TS funnel status"

log "port 443 listeners (LAN/loopback = Caddy, tailscale0 = tailscaled)"
adb_root "ss -tlnp 2>/dev/null | grep ':443 ' || true"

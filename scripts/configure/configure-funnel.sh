#!/usr/bin/env bash
# Configure Tailscale Funnel on the phone for public HTTPS webhooks (e.g. Alexa).
#
# Tailscale Funnel is served directly by tailscaled (no extra process-compose
# daemon needed) and persisted in /data/adb/tailscale/tailscaled.state.
#
# Caddy binds :443 only on LAN/loopback (192.168.15.188, 127.0.0.1), leaving
# tailscale0:443 free for tailscaled.
#
# Usage:
#   ./scripts/configure/configure-funnel.sh           # enable /alexa -> Caddy loopback 127.0.0.1:18787 -> Asus
#   ./scripts/configure/configure-funnel.sh --wait    # wait for Tailscale Admin Console approval if Funnel is not yet enabled
#   ./scripts/configure/configure-funnel.sh --reset   # turn off all Funnel/Serve rules

source "$(dirname "$0")/../lib.sh"

TS_DIR=/data/adb/tailscale
TS="$TS_DIR/tailscale --socket=$TS_DIR/tailscaled.sock"
FUNNEL_PATH="${TAILSCALE_FUNNEL_PATH:-/alexa}"
FUNNEL_UPSTREAM="${ALEXA_SKILL_UPSTREAM:-http://127.0.0.1:18787/alexa}"

RESET=0
WAIT=0
for arg in "$@"; do
	case "$arg" in
	--reset | --off) RESET=1 ;;
	--wait) WAIT=1 ;;
	-h | --help)
		sed -n '2,15p' "$0"
		exit 0
		;;
	*) die "unknown option: $arg" ;;
	esac
done

connect

if [[ "$RESET" -eq 1 ]]; then
	log "resetting Tailscale Funnel / Serve config"
	adb_root "$TS funnel reset"
	adb_root "$TS funnel status"
	exit 0
fi

# Make sure Caddy is not holding wildcard *:443 (0.0.0.0:443 / [::]:443).
if adb_root "ss -tln 2>/dev/null | grep -E '(\*|0\.0\.0\.0|\[::\]):443 '" >/dev/null 2>&1; then
	die "wildcard :443 is bound (likely Caddy) - run 'mise run caddy-install -- --config-only' first"
fi

# Clear any previous blocked `tailscale` CLI process on the phone (leaves tailscaled untouched).
adb_root "pkill -x tailscale 2>/dev/null || true"

# Reset previous Funnel/Serve routes so old paths (e.g. bare /alexa) are removed.
adb_root "$TS funnel reset" >/dev/null 2>&1 || true

log "enabling Tailscale Funnel: $FUNNEL_PATH -> $FUNNEL_UPSTREAM"
if [[ "$WAIT" -eq 1 ]]; then
	adb_root "$TS funnel --bg --yes --set-path=$FUNNEL_PATH $FUNNEL_UPSTREAM"
else
	# Without --wait, fail fast if Funnel is not yet enabled in the tailnet ACL
	# (otherwise `tailscale funnel` blocks indefinitely waiting for browser approval).
	rc=0
	adb_root "timeout 5 $TS funnel --bg --yes --set-path=$FUNNEL_PATH $FUNNEL_UPSTREAM" || rc=$?
	if [[ "$rc" -ne 0 ]]; then
		adb_root "pkill -x tailscale 2>/dev/null || true"
		warn "Funnel is not enabled yet on your tailnet (or timed out)."
		warn "Open the Tailscale Admin Console URL printed above, enable Funnel, then re-run 'mise run funnel-config'."
		exit 1
	fi
fi

log "Tailscale Funnel status"
adb_root "$TS funnel status"

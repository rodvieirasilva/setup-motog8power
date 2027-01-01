#!/usr/bin/env bash
# Deploy the Glance dashboard + phone-status to the phone and keep them running.
#
# - installs the arm64 release binaries to /data/adb/glance
# - deploys glance/glance.yml and glance/phone-status.toml
# - restarts them (process-compose owns them when it is running)
# - Caddy serves it as home.arpa (see caddy/Caddyfile, dns-rewrites.conf)
#
# Requires: built binaries (mise run glance-build), root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

GLANCE_DIR=/data/adb/glance
GLANCE_PORT=8085
STATS_PORT=8089
BIN_DIR="$REPO_ROOT/.build/glance"

for f in glance phone-status; do
	[[ -x "$BIN_DIR/$f" ]] || die "$f not built - run: mise run glance-build"
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

adb_dev push "$BIN_DIR/glance" /data/local/tmp/glance >/dev/null
adb_dev push "$BIN_DIR/phone-status" /data/local/tmp/phone-status >/dev/null
adb_dev push "$REPO_ROOT/glance/glance.yml" /data/local/tmp/glance.yml >/dev/null
adb_dev push "$REPO_ROOT/glance/phone-status.toml" /data/local/tmp/phone-status.toml >/dev/null
adb_dev push "$BIN_DIR/VERSION" /data/local/tmp/glance-version >/dev/null
# stop the old processes first - copying over a running binary fails (ETXTBSY)
adb_root "pkill -x glance; pkill -x phone-status; pkill -x phone-stats" || true
sleep 1

adb_root "mkdir -p $GLANCE_DIR/assets"
for asset in "$REPO_ROOT"/glance/assets/*; do
	adb_dev push "$asset" "/data/local/tmp/$(basename "$asset")" >/dev/null
	adb_root "cp /data/local/tmp/$(basename "$asset") $GLANCE_DIR/assets/ && rm /data/local/tmp/$(basename "$asset")"
done
adb_root "mkdir -p $GLANCE_DIR
  cp /data/local/tmp/glance /data/local/tmp/phone-status $GLANCE_DIR/
  cp /data/local/tmp/glance.yml $GLANCE_DIR/glance.yml
  cp /data/local/tmp/phone-status.toml $GLANCE_DIR/phone-status.toml
  cp /data/local/tmp/glance-version $GLANCE_DIR/VERSION
  chmod 755 $GLANCE_DIR/glance $GLANCE_DIR/phone-status
  rm /data/local/tmp/glance /data/local/tmp/phone-status /data/local/tmp/glance.yml /data/local/tmp/phone-status.toml /data/local/tmp/glance-version"
log "installed $GLANCE_DIR (glance + phone-status + glance.yml + phone-status.toml)"

# Optional AdGuard Home credentials + OpenObserve public dashboard slugs for
# Glance (600, outside git). Loaded from .env / ~/.credentials via scripts/lib.sh.
(
	umask 077
	: >"$TMP/glance.env"
	if [[ -n "$DNS_UI_PASSWORD" ]]; then
		printf 'ADGUARD_USER=%s\nADGUARD_PASSWORD=%s\n' "$DNS_UI_USER" "$DNS_UI_PASSWORD" >>"$TMP/glance.env"
	else
		warn "MOTOG8POWER_DNS_UI_PASSWORD not set - Glance dns-stats widget will not authenticate"
	fi
	for k in OPENOBSERVE_PUB_HOMELAB OPENOBSERVE_PUB_CADDY OPENOBSERVE_PUB_APPS OPENOBSERVE_PUB_ENGINE OPENOBSERVE_PUB_INFRA OPENOBSERVE_PUB_UPTIME OPENOBSERVE_PUB_ANALYTICS; do
		if [[ -n "${!k:-}" ]]; then
			printf '%s=%s\n' "$k" "${!k}" >>"$TMP/glance.env"
		fi
	done
)
if [[ -s "$TMP/glance.env" ]]; then
	adb_dev push "$TMP/glance.env" /data/local/tmp/glance.env >/dev/null
	adb_root "cp /data/local/tmp/glance.env $GLANCE_DIR/.env
	  chmod 600 $GLANCE_DIR/.env
	  rm -f /data/local/tmp/glance.env"
	log "installed Glance runtime secrets/slugs (600, $GLANCE_DIR/.env)"
fi

# Optional GitHub token for the release checks (60 -> 5000 requests/hour).
# It comes from the host's gh login and is never stored in the repo; a stale
# token is harmless - the checks fall back to anonymous.
if command -v gh >/dev/null 2>&1 && token="$(gh auth token 2>/dev/null)" && [[ -n "$token" ]]; then
	printf '%s\n' "$token" >"$TMP/github-token"
	adb_dev push "$TMP/github-token" /data/local/tmp/github-token >/dev/null
	adb_root "cp /data/local/tmp/github-token $GLANCE_DIR/github-token
	  chmod 600 $GLANCE_DIR/github-token
	  rm /data/local/tmp/github-token"
	log "installed the GitHub token from gh auth token (600, $GLANCE_DIR/github-token)"
else
	log "no gh auth token - GitHub checks stay anonymous"
fi

# process-compose owns glance/phone-status while it is running; the Magisk
# boot script is only for a phone without process-compose.
if pc_running; then
	remove_boot_scripts 89-glance.sh
else
	install_boot_script 89-glance.sh <<EOF
#!/system/bin/sh
# Start the Glance dashboard + phone-status (installed by setup-motog8power)
sleep 10
cd $GLANCE_DIR
# Go needs the Android CA store for https (GitHub release checks).
SSL_CERT_DIR=/system/etc/security/cacerts
# waxum API token for /status replies and WhatsApp alerts.
PHONE_STATUS_WAXUM_TOKEN=\$(sed -n 's/^SUPERADMIN_TOKEN=//p' /data/adb/waxum/.env 2>/dev/null)
# GitHub token for the release checks (optional: anonymous when missing).
GITHUB_TOKEN=\$(cat /data/adb/glance/github-token 2>/dev/null)
# Boot-script processes get no TZ, so Go would print every time in UTC.
TZ=\$(/system/bin/getprop persist.sys.timezone 2>/dev/null)
[ -n "\$TZ" ] || TZ=\$(cat /data/property/persist.sys.timezone 2>/dev/null)
export SSL_CERT_DIR PHONE_STATUS_WAXUM_TOKEN GITHUB_TOKEN TZ
nohup $GLANCE_DIR/phone-status serve --config $GLANCE_DIR/phone-status.toml >> $GLANCE_DIR/stats.log 2>&1 &
[ -f $GLANCE_DIR/.env ] && { set -a; . $GLANCE_DIR/.env; set +a; }
nohup $GLANCE_DIR/glance --config $GLANCE_DIR/glance.yml >> $GLANCE_DIR/glance.log 2>&1 &
EOF
	log "installed /data/adb/service.d/89-glance.sh"
fi

# Restart so the running processes get the new binaries. Under process-compose
# the restart also restores the environment from the YAML (CA store, tokens).
if pc_running; then
	pc_restart phone-status || true
	pc_restart glance || true
else
	adb_root "pkill -x glance; pkill -x phone-status; sh /data/adb/service.d/89-glance.sh"
	sleep 13
fi

adb_root "ss -tln | grep -E \":($GLANCE_PORT|$STATS_PORT) \"" >/dev/null ||
	die "glance/phone-status not listening - check $GLANCE_DIR/*.log"
log "dashboard running: http://$MOTOG8POWER_IP:$GLANCE_PORT (home.arpa via Caddy)"

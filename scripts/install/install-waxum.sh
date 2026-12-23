#!/usr/bin/env bash
# Deploy waxum (WhatsApp API gateway) config to the phone and keep it running.
#
# - writes the config (.env) from this repo's .env and ~/.credentials
# - installs a Magisk boot script
# - restarts the service and checks the API port
#
# The binary itself is installed and updated by the on-phone updater
# (scripts/phone/update-all.sh, artifact from the patched rodvieirasilva/waxum fork CI).
#
# Requires: root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

WAXUM_DIR=/data/adb/waxum
PORT="${WAXUM_PORT:-3451}"

: "${WAXUM_JWT_SECRET:?missing WAXUM_JWT_SECRET in ~/.credentials}"
: "${WAXUM_SUPERADMIN_TOKEN:?missing WAXUM_SUPERADMIN_TOKEN in ~/.credentials}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/waxum.env" <<EOF
# waxum on the Moto G8 Power (managed by setup-motog8power)
PORT=$PORT
DATABASE_URL=sqlite://$WAXUM_DIR/waxum.db
WHATSAPP_STORAGE_PATH=$WAXUM_DIR/whatsapp_sessions
JWT_SECRET=$WAXUM_JWT_SECRET
SUPERADMIN_TOKEN=$WAXUM_SUPERADMIN_TOKEN
PUBLIC_BASE_URL=http://waxum.home.arpa
# Allow webhooks to target the LAN (mymessages on the NAS) - opt-in SSRF bypass
WAXUM_ALLOW_PRIVATE_WEBHOOKS=${WAXUM_ALLOW_PRIVATE_WEBHOOKS:-1}
# Messaging bridge (PicoClaw): also forward the session's own messages, but
# only when they address the bot - "@bot ..." or "/bot ...". The agent's
# replies are own messages too and are not prefixed, so they do not loop back.
BRIDGE_INCLUDE_OWN_MESSAGES=${BRIDGE_INCLUDE_OWN_MESSAGES:-1}
BRIDGE_OWN_PREFIXES=${BRIDGE_OWN_PREFIXES:-@bot,/bot,@pico,/pico}
# The sender JID carries a per-device suffix (2073...:31@lid) that changes
# between messages - strip it so allow-lists match the account.
BRIDGE_STRIP_DEVICE=${BRIDGE_STRIP_DEVICE:-1}
EOF
adb_dev push "$TMP/waxum.env" /data/local/tmp/waxum.env >/dev/null

adb_root "mkdir -p $WAXUM_DIR
  cp /data/local/tmp/waxum.env $WAXUM_DIR/.env
  chmod 600 $WAXUM_DIR/.env
  rm -f /data/local/tmp/waxum.env"
log "installed $WAXUM_DIR/.env"

# process-compose owns waxum while it is running; the Magisk boot script is
# only for a phone without process-compose.
if pc_running; then
	remove_boot_scripts 91-waxum.sh
else
	install_boot_script 91-waxum.sh <<EOF
#!/system/bin/sh
# Start waxum (WhatsApp API gateway) - installed by setup-motog8power
# A reboot leaves the instance lock behind with a pid from the previous boot
# (which can be reused), so a lock older than this boot is stale: drop it.
lock=$WAXUM_DIR/whatsapp_sessions/.waxum.lock
btime=\$(grep btime /proc/stat | tr -dc 0-9)
lmtime=\$(stat -c %Y \$lock 2>/dev/null || echo 0)
[ "\$lmtime" -lt "\$btime" ] && rm -f \$lock
sleep 12
cd $WAXUM_DIR
nohup $WAXUM_DIR/waxum >> $WAXUM_DIR/waxum.log 2>&1 &
EOF
fi

if ! adb_root "test -x $WAXUM_DIR/waxum"; then
	warn "waxum binary is not installed - run the updater on the phone (ua) to fetch it"
	exit 0
fi

if pc_running; then
	pc_restart waxum || true
else
	adb_root "pkill -x waxum" || true
	sleep 1
	adb_root "cd $WAXUM_DIR; nohup $WAXUM_DIR/waxum >> $WAXUM_DIR/waxum.log 2>&1 &"
fi
sleep 5

adb_root "ss -tln | grep \":$PORT \"" >/dev/null ||
	die "waxum is not listening on $PORT - check $WAXUM_DIR/waxum.log"
log "waxum running: http://$MOTOG8POWER_IP:$PORT  (dashboard: http://waxum.home.arpa)"

#!/usr/bin/env bash
# Deploy PicoClaw's Asus SSH access, workspace policy and exec allow-list.
#
# - installs ssh.local/{config,id_ed25519,id_ed25519.pub,known_hosts} for
#   PicoClaw (root) and the Termux user
# - deploys picoclaw/AGENT.md to the PicoClaw workspace
# - adds ^ssh asus(\s|$) to tools.exec.custom_allow_patterns so `ssh asus`
#   commands are not blocked by the generic `ssh ...@` deny pattern
# - restarts PicoClaw (and its launcher) and verifies `ssh asus` from the phone
#
# Local files under ssh.local/ are gitignored: they hold the private key and
# SSH config. See README.md for how to create them.
#
# Requires: root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

PICOCLAW_DIR=/data/adb/picoclaw
PICOCLAW_HOME=$PICOCLAW_DIR/.picoclaw
WORKSPACE=$PICOCLAW_HOME/workspace
CONFIG=$PICOCLAW_HOME/config.json
SSH_LOCAL="$REPO_ROOT/ssh.local"
AGENT_MD="$REPO_ROOT/picoclaw/AGENT.md"
ALLOW_PATTERN='^ssh asus(\s|$)'

for f in "$SSH_LOCAL/config" "$SSH_LOCAL/id_ed25519" "$SSH_LOCAL/id_ed25519.pub" "$AGENT_MD"; do
	[[ -f "$f" ]] || die "missing $f - create the local files under ssh.local/ (see README.md)"
done

adb_root "test -d $WORKSPACE" || die "PicoClaw workspace not found at $WORKSPACE"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "installing PicoClaw workspace policy"
adb_dev push "$AGENT_MD" /data/local/tmp/picoclaw-AGENT.md >/dev/null

log "installing PicoClaw -> Asus SSH config and key"
for f in config id_ed25519 id_ed25519.pub; do
	adb_dev push "$SSH_LOCAL/$f" "/data/local/tmp/picoclaw-ssh-$f" >/dev/null
done
if [[ -f "$SSH_LOCAL/known_hosts" ]]; then
	adb_dev push "$SSH_LOCAL/known_hosts" /data/local/tmp/picoclaw-ssh-known_hosts >/dev/null
fi

TERMUX_OWNER="$(adb_root "stat -c %u:%g $TERMUX_HOME" | tr -d '\r\n')"
[[ -n "$TERMUX_OWNER" ]] || die "could not detect the Termux owner"

adb_root "mkdir -p $PICOCLAW_DIR/.ssh $TERMUX_HOME/.ssh
  cp /data/local/tmp/picoclaw-AGENT.md $WORKSPACE/AGENT.md
  chmod 644 $WORKSPACE/AGENT.md
  cp /data/local/tmp/picoclaw-ssh-config $PICOCLAW_DIR/.ssh/config
  cp /data/local/tmp/picoclaw-ssh-config $TERMUX_HOME/.ssh/config
  cp /data/local/tmp/picoclaw-ssh-id_ed25519 $PICOCLAW_DIR/.ssh/id_ed25519
  cp /data/local/tmp/picoclaw-ssh-id_ed25519 $TERMUX_HOME/.ssh/id_ed25519
  cp /data/local/tmp/picoclaw-ssh-id_ed25519.pub $PICOCLAW_DIR/.ssh/id_ed25519.pub
  cp /data/local/tmp/picoclaw-ssh-id_ed25519.pub $TERMUX_HOME/.ssh/id_ed25519.pub
  chmod 700 $PICOCLAW_DIR/.ssh $TERMUX_HOME/.ssh
  chmod 600 $PICOCLAW_DIR/.ssh/config $PICOCLAW_DIR/.ssh/id_ed25519
  chmod 600 $TERMUX_HOME/.ssh/config $TERMUX_HOME/.ssh/id_ed25519
  chmod 644 $PICOCLAW_DIR/.ssh/id_ed25519.pub $TERMUX_HOME/.ssh/id_ed25519.pub
  chown $TERMUX_OWNER $TERMUX_HOME/.ssh/config $TERMUX_HOME/.ssh/id_ed25519 $TERMUX_HOME/.ssh/id_ed25519.pub"
if [[ -f "$SSH_LOCAL/known_hosts" ]]; then
	adb_root "cp /data/local/tmp/picoclaw-ssh-known_hosts $PICOCLAW_DIR/.ssh/known_hosts
  cp /data/local/tmp/picoclaw-ssh-known_hosts $TERMUX_HOME/.ssh/known_hosts
  chmod 644 $PICOCLAW_DIR/.ssh/known_hosts $TERMUX_HOME/.ssh/known_hosts
  chown $TERMUX_OWNER $TERMUX_HOME/.ssh/known_hosts"
fi
adb_root "rm -f /data/local/tmp/picoclaw-AGENT.md /data/local/tmp/picoclaw-ssh-config /data/local/tmp/picoclaw-ssh-id_ed25519 /data/local/tmp/picoclaw-ssh-id_ed25519.pub /data/local/tmp/picoclaw-ssh-known_hosts"

log "adding exec allow pattern: $ALLOW_PATTERN"
adb_root "cat $CONFIG" >"$TMP/config.json"
python3 - "$TMP/config.json" "$ALLOW_PATTERN" <<'PY'
import json
import sys

path, pattern = sys.argv[1], sys.argv[2]
with open(path) as f:
    cfg = json.load(f)
exec_cfg = cfg.setdefault("tools", {}).setdefault("exec", {})
patterns = exec_cfg.setdefault("custom_allow_patterns", [])
if pattern not in patterns:
    patterns.append(pattern)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
print("custom_allow_patterns:", patterns)
PY
adb_dev push "$TMP/config.json" /data/local/tmp/picoclaw-config.json >/dev/null
adb_root "cp /data/local/tmp/picoclaw-config.json $CONFIG
  chmod 600 $CONFIG
  rm -f /data/local/tmp/picoclaw-config.json"

if pc_running; then
	log "restarting picoclaw and launcher"
	adb_root "$PC_BIN process stop picoclaw-launcher -p $PC_PORT" >/dev/null 2>&1 || true
	pc_restart picoclaw || true
	sleep 6
	adb_root "$PC_BIN process start picoclaw-launcher -p $PC_PORT" >/dev/null 2>&1 || true
	sleep 3
fi

log "verifying ssh asus from the phone"
asus_host="$(adb_root "/data/data/com.termux/files/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=5 asus hostname" 2>/dev/null | tr -d '\r\n')"
if [[ "$asus_host" != "asus" ]]; then
	die "ssh asus from the phone failed (got: ${asus_host:-no output}) - authorize ssh.local/id_ed25519.pub on Asus (see ~/dev/setup-asus)"
fi

log "PicoClaw configured: ssh asus works from the phone; heavy commands are documented in $WORKSPACE/AGENT.md"

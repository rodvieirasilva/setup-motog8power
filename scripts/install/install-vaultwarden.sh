#!/usr/bin/env bash
# Deploy Vaultwarden (Bitwarden-compatible password vault) to the phone.
#
# - installs the cross-built arm64 binary to /data/adb/vaultwarden
# - deploys the web vault (static files)
# - creates .env on first install (admin token from ~/.credentials) and data/
# - restarts it through process-compose; Caddy serves vault.home.arpa
#
# Backups: the SQLite database lives in /data/adb/vaultwarden/data - copy it
# (or the whole directory) off the phone regularly.
#
# Requires: built artifacts (mise run vaultwarden-build), root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

VW_DIR=/data/adb/vaultwarden
VW_PORT=8222
BIN_DIR="$REPO_ROOT/.build/vaultwarden-android/aarch64-linux-android/release"
WEB_VAULT_DIR="$REPO_ROOT/.build/vaultwarden/web-vault"

[[ -x "$BIN_DIR/vaultwarden" ]] || die "vaultwarden not built - run: mise run vaultwarden-build"
[[ -f "$WEB_VAULT_DIR/index.html" ]] || die "web vault missing - run: mise run vaultwarden-build"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

adb_dev push "$BIN_DIR/vaultwarden" /data/local/tmp/vaultwarden >/dev/null
adb_root "mkdir -p $VW_DIR/data
  cp /data/local/tmp/vaultwarden $VW_DIR/vaultwarden
  chmod 755 $VW_DIR/vaultwarden
  rm /data/local/tmp/vaultwarden"

# The web vault is many small files: ship one tar instead of hundreds of pushes.
tar -C "$WEB_VAULT_DIR" -cf "$TMP/web-vault.tar" .
adb_dev push "$TMP/web-vault.tar" /data/local/tmp/web-vault.tar >/dev/null
adb_root "rm -rf $VW_DIR/web-vault
  mkdir -p $VW_DIR/web-vault
  tar -xf /data/local/tmp/web-vault.tar -C $VW_DIR/web-vault
  rm /data/local/tmp/web-vault.tar"

# .env holds secrets and is only created once - never overwrite it.
if [[ -z "$(adb_root "cat $VW_DIR/.env 2>/dev/null" || true)" ]]; then
	admin_token="${VAULTWARDEN_ADMIN_TOKEN:-}"
	{
		echo "# Vaultwarden configuration - deployed by install-vaultwarden.sh"
		echo "# Set SIGNUPS_ALLOWED=false after creating your account."
		echo "DATA_FOLDER=$VW_DIR/data"
		echo "WEB_VAULT_ENABLED=true"
		echo "WEB_VAULT_FOLDER=$VW_DIR/web-vault"
		echo "ROCKET_ADDRESS=127.0.0.1"
		echo "ROCKET_PORT=$VW_PORT"
		echo "DOMAIN=https://vault.home.arpa"
		echo "SIGNUPS_ALLOWED=true"
		echo "IP_HEADER=X-Forwarded-For"
		echo "ADMIN_TOKEN=$admin_token"
	} >"$TMP/vaultwarden.env"
	adb_dev push "$TMP/vaultwarden.env" /data/local/tmp/vaultwarden.env >/dev/null
	adb_root "cp /data/local/tmp/vaultwarden.env $VW_DIR/.env
	  chmod 600 $VW_DIR/.env
	  rm /data/local/tmp/vaultwarden.env"
	if [[ -z "$admin_token" ]]; then
		warn "ADMIN_TOKEN is empty (set VAULTWARDEN_ADMIN_TOKEN in ~/.credentials to enable /admin)"
	fi
	log "created $VW_DIR/.env (600)"
else
	log "$VW_DIR/.env already exists - left untouched"
fi
adb_root "chmod 700 $VW_DIR $VW_DIR/data"

if pc_running; then
	pc_restart vaultwarden || true
	sleep 3
fi

adb_root "ss -tln | grep -E \":$VW_PORT \"" >/dev/null ||
	die "vaultwarden not listening on :$VW_PORT - check the process-compose logs"
log "vaultwarden running on 127.0.0.1:$VW_PORT (vault.home.arpa via Caddy)"
log "data to back up: $VW_DIR/data"

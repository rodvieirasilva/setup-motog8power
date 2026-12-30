#!/usr/bin/env bash
# Install or update StatLite (PVRLabs/statlite) on the phone.
#
# - downloads the latest linux-arm64 release and verifies its SHA-256 checksum
# - installs binary + VERSION + statlite/statlite.yaml to /data/adb/statlite
# - restarts statlite through process-compose and checks /healthz
#
# Usage: ./scripts/install/install-statlite.sh [--config-only]

source "$(dirname "$0")/../lib.sh"

connect
require_cmd gh tar

DIR=/data/adb/statlite
PORT=9090
CONFIG="$REPO_ROOT/statlite/statlite.yaml"
[[ -f "$CONFIG" ]] || die "missing $CONFIG"

CONFIG_ONLY=0
for arg in "$@"; do
	case "$arg" in
	--config-only) CONFIG_ONLY=1 ;;
	-h | --help)
		sed -n '2,9p' "$0"
		exit 0
		;;
	*) die "unknown option: $arg" ;;
	esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$CONFIG_ONLY" -eq 0 ]]; then
	VERSION="$(gh release view --repo PVRLabs/statlite --json tagName -q .tagName)"
	ASSET="statlite_${VERSION#v}_linux_arm64.tar.gz"
	log "downloading StatLite $VERSION (linux arm64)"
	gh release download "$VERSION" --repo PVRLabs/statlite \
		--pattern "$ASSET" --pattern "$ASSET.sha256" --dir "$TMP" --clobber
	if command -v sha256sum >/dev/null 2>&1; then
		(cd "$TMP" && sha256sum -c "$ASSET.sha256" >/dev/null) || die "checksum failed for $ASSET"
	fi
	tar xzf "$TMP/$ASSET" -C "$TMP" statlite
	printf '%s\n' "$VERSION" >"$TMP/VERSION"

	adb_dev push "$TMP/statlite" /data/local/tmp/statlite >/dev/null
	adb_dev push "$TMP/VERSION" /data/local/tmp/statlite-version >/dev/null

	# Stop before overwriting to avoid ETXTBSY.
	if pc_running; then
		adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process stop statlite -p $PC_PORT" >/dev/null 2>&1 || true
		sleep 1
	else
		adb_root "pkill -x statlite" || true
		sleep 1
	fi

	adb_root "mkdir -p $DIR $DIR/tmp
	  cp /data/local/tmp/statlite $DIR/statlite
	  cp /data/local/tmp/statlite-version $DIR/VERSION
	  chmod 755 $DIR/statlite
	  chmod 644 $DIR/VERSION
	  rm -f /data/local/tmp/statlite /data/local/tmp/statlite-version"
fi

adb_dev push "$CONFIG" /data/local/tmp/statlite.yaml >/dev/null
adb_root "mkdir -p $DIR $DIR/tmp
  cp /data/local/tmp/statlite.yaml $DIR/statlite.yaml
  chmod 644 $DIR/statlite.yaml
  chown -R root:root $DIR
  rm -f /data/local/tmp/statlite.yaml"

if pc_running; then
	pc_restart statlite || adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process start statlite -p $PC_PORT" >/dev/null 2>&1 || true
	sleep 3
	adb_root "curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:$PORT/healthz" | grep -qx 200 ||
		warn "statlite /healthz did not answer 200 yet - check process-compose logs"
else
	warn "process-compose is not running - deploy process-compose.yaml to start statlite"
fi

log "StatLite deployed: http://statlite.home.arpa (127.0.0.1:$PORT)"

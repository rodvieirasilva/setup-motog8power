#!/usr/bin/env bash
# Install or update OpenObserve + vmagent + otelcol-host on the phone.
#
# - downloads the latest OpenObserve linux-arm64-musl binary and VictoriaMetrics
#   vmagent (verified by SHA-256), and cross-builds minimal otelcol-host into
#   .build/openobserve/
# - deploys binaries, env.defaults, vmagent.yaml and otelcol.yaml to
#   /data/adb/openobserve
# - deploys root-only .env, .password and .auth_b64 (outside git)
# - restarts openobserve, vmagent and otelcol-host through process-compose
#
# Usage: ./scripts/install/install-openobserve.sh [--config-only] [--update]

source "$(dirname "$0")/../lib.sh"

connect
require_cmd curl gh tar

DIR=/data/adb/openobserve
OO_PORT=5080
VMA_PORT=8429
OTEL_PORT=13133
BUILD_DIR="$REPO_ROOT/.build/openobserve"
ENV_DEFAULTS="$REPO_ROOT/openobserve/env.defaults"
VMA_CONFIG="$REPO_ROOT/openobserve/vmagent.yaml"
OTEL_CONFIG="$REPO_ROOT/openobserve/otelcol.yaml"
OTEL_MANIFEST="$REPO_ROOT/openobserve/otelcol-manifest.yaml"

[[ -f "$ENV_DEFAULTS" ]] || die "missing $ENV_DEFAULTS"
[[ -f "$VMA_CONFIG" ]] || die "missing $VMA_CONFIG"
[[ -f "$OTEL_CONFIG" ]] || die "missing $OTEL_CONFIG"
[[ -f "$OTEL_MANIFEST" ]] || die "missing $OTEL_MANIFEST"

CONFIG_ONLY=0
UPDATE_BINS=0
for arg in "$@"; do
	case "$arg" in
	--config-only) CONFIG_ONLY=1 ;;
	--update) UPDATE_BINS=1 ;;
	-h | --help)
		sed -n '2,12p' "$0"
		exit 0
		;;
	*) die "unknown option: $arg" ;;
	esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$CONFIG_ONLY" -eq 0 ]]; then
	mkdir -p "$BUILD_DIR"

	oo_ver="$(cat "$BUILD_DIR/VERSION" 2>/dev/null || true)"
	if [[ ! -x "$BUILD_DIR/openobserve" || "$UPDATE_BINS" -eq 1 ]]; then
		oo_ver="$(gh release view --repo openobserve/openobserve --json tagName -q .tagName)"
	fi
	if [[ ! -x "$BUILD_DIR/openobserve" || "$(cat "$BUILD_DIR/VERSION" 2>/dev/null || true)" != "$oo_ver" ]]; then
		oo_url="https://downloads.openobserve.ai/releases/openobserve/$oo_ver/openobserve-$oo_ver-linux-arm64-musl.tar.gz"
		log "downloading OpenObserve $oo_ver (linux arm64 musl)"
		curl -fSL -o "$TMP/openobserve.tar.gz" "$oo_url"
		tar xzf "$TMP/openobserve.tar.gz" -C "$TMP" openobserve
		cp "$TMP/openobserve" "$BUILD_DIR/openobserve"
		chmod 755 "$BUILD_DIR/openobserve"
		printf '%s\n' "$oo_ver" >"$BUILD_DIR/VERSION"
	fi

	vma_ver="$(cat "$BUILD_DIR/VMAGENT_VERSION" 2>/dev/null || true)"
	if [[ ! -x "$BUILD_DIR/vmagent" || "$UPDATE_BINS" -eq 1 ]]; then
		vma_ver="$(gh release view --repo VictoriaMetrics/VictoriaMetrics --json tagName -q .tagName)"
	fi
	if [[ ! -x "$BUILD_DIR/vmagent" || "$(cat "$BUILD_DIR/VMAGENT_VERSION" 2>/dev/null || true)" != "$vma_ver" ]]; then
		vma_asset="vmutils-linux-arm64-${vma_ver}.tar.gz"
		vma_sums="vmutils-linux-arm64-${vma_ver}_checksums.txt"
		log "downloading vmagent $vma_ver (linux arm64)"
		gh release download "$vma_ver" --repo VictoriaMetrics/VictoriaMetrics \
			--pattern "$vma_asset" --pattern "$vma_sums" --dir "$TMP" --clobber
		if command -v sha256sum >/dev/null 2>&1; then
			(cd "$TMP" && grep "  $vma_asset$" "$vma_sums" | sha256sum -c - >/dev/null) ||
				die "checksum failed for $vma_asset"
		fi
		tar xzf "$TMP/$vma_asset" -C "$TMP" vmagent-prod
		cp "$TMP/vmagent-prod" "$BUILD_DIR/vmagent"
		chmod 755 "$BUILD_DIR/vmagent"
		printf '%s\n' "$vma_ver" >"$BUILD_DIR/VMAGENT_VERSION"
	fi

	otel_ver="v$(sed -n 's/^  version: *//p' "$OTEL_MANIFEST" | head -1)"
	if [[ ! -x "$BUILD_DIR/otelcol-host" || "$UPDATE_BINS" -eq 1 || "$(cat "$BUILD_DIR/OTELCOL_VERSION" 2>/dev/null || true)" != "$otel_ver" ]]; then
		require_cmd go
		log "cross-building minimal otelcol-host $otel_ver (linux arm64)"
		(cd "$REPO_ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go run "go.opentelemetry.io/collector/cmd/builder@${otel_ver}" --config="$OTEL_MANIFEST" --ldflags="-s -w")
		cp "$BUILD_DIR/otelcol-src/otelcol-host" "$BUILD_DIR/otelcol-host"
		chmod 755 "$BUILD_DIR/otelcol-host"
		printf '%s\n' "$otel_ver" >"$BUILD_DIR/OTELCOL_VERSION"
	fi

	log "pushing OpenObserve ($oo_ver), vmagent ($vma_ver) and otelcol-host ($otel_ver) to phone"
	adb_dev push "$BUILD_DIR/openobserve" /data/local/tmp/openobserve >/dev/null
	adb_dev push "$BUILD_DIR/vmagent" /data/local/tmp/vmagent >/dev/null
	adb_dev push "$BUILD_DIR/otelcol-host" /data/local/tmp/otelcol-host >/dev/null
	adb_dev push "$BUILD_DIR/VERSION" /data/local/tmp/oo-version >/dev/null
	adb_dev push "$BUILD_DIR/VMAGENT_VERSION" /data/local/tmp/vma-version >/dev/null
	adb_dev push "$BUILD_DIR/OTELCOL_VERSION" /data/local/tmp/otel-version >/dev/null

	# Stop before overwriting to avoid ETXTBSY.
	if pc_running; then
		adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process stop otelcol-host -p $PC_PORT" >/dev/null 2>&1 || true
		adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process stop vmagent -p $PC_PORT" >/dev/null 2>&1 || true
		adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process stop openobserve -p $PC_PORT" >/dev/null 2>&1 || true
	fi
	adb_root "pkill -x otelcol-host || true; pkill -x vmagent || true; pkill -x openobserve || true" >/dev/null 2>&1 || true
	sleep 1

	adb_root "mkdir -p $DIR/data $DIR/tmp $DIR/vmagent-data
	  cp /data/local/tmp/openobserve $DIR/openobserve
	  cp /data/local/tmp/vmagent $DIR/vmagent
	  cp /data/local/tmp/otelcol-host $DIR/otelcol-host
	  cp /data/local/tmp/oo-version $DIR/VERSION
	  cp /data/local/tmp/vma-version $DIR/VMAGENT_VERSION
	  cp /data/local/tmp/otel-version $DIR/OTELCOL_VERSION
	  chmod 755 $DIR/openobserve $DIR/vmagent $DIR/otelcol-host
	  chmod 644 $DIR/VERSION $DIR/VMAGENT_VERSION $DIR/OTELCOL_VERSION
	  rm -f /data/local/tmp/openobserve /data/local/tmp/vmagent /data/local/tmp/otelcol-host /data/local/tmp/oo-version /data/local/tmp/vma-version /data/local/tmp/otel-version"
fi

adb_dev push "$ENV_DEFAULTS" /data/local/tmp/oo-env.defaults >/dev/null
adb_dev push "$VMA_CONFIG" /data/local/tmp/vmagent.yaml >/dev/null
adb_dev push "$OTEL_CONFIG" /data/local/tmp/otelcol.yaml >/dev/null

# If OPENOBSERVE_USER / OPENOBSERVE_PASSWORD are set in .env or ~/.credentials,
# deploy them to root-only /data/adb/openobserve/.env (outside git).
if [[ -n "${OPENOBSERVE_PASSWORD:-}" ]]; then
	(
		umask 077
		printf 'ZO_ROOT_USER_EMAIL=%s\nZO_ROOT_USER_PASSWORD=%s\n' \
			"${OPENOBSERVE_USER:-admin@local.arpa}" "$OPENOBSERVE_PASSWORD" >"$TMP/oo.env"
	)
	adb_dev push "$TMP/oo.env" /data/local/tmp/oo.env >/dev/null
fi

cat >"$TMP/setup-env.sh" <<EOF
#!/system/bin/sh
set -e
mkdir -p $DIR/data $DIR/tmp $DIR/vmagent-data
cp /data/local/tmp/oo-env.defaults $DIR/env.defaults
cp /data/local/tmp/vmagent.yaml $DIR/vmagent.yaml
cp /data/local/tmp/otelcol.yaml $DIR/otelcol.yaml
chmod 644 $DIR/env.defaults $DIR/vmagent.yaml $DIR/otelcol.yaml
rm -f /data/local/tmp/oo-env.defaults /data/local/tmp/vmagent.yaml /data/local/tmp/otelcol.yaml
if [ -f /data/local/tmp/oo.env ]; then
  cp /data/local/tmp/oo.env $DIR/.env
  chmod 600 $DIR/.env
  rm -f /data/local/tmp/oo.env
elif [ ! -f $DIR/.env ]; then
  pw="Aa1!\$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  printf 'ZO_ROOT_USER_EMAIL=%s\nZO_ROOT_USER_PASSWORD=%s\n' '${OPENOBSERVE_USER:-admin@local.arpa}' "\$pw" > $DIR/.env
  chmod 600 $DIR/.env
fi
email=\$(sed -n 's/^ZO_ROOT_USER_EMAIL=//p' $DIR/.env | head -1)
pw=\$(sed -n 's/^ZO_ROOT_USER_PASSWORD=//p' $DIR/.env | head -1)
printf '%s' "\$pw" > $DIR/.password
printf '%s:%s' "\$email" "\$pw" | base64 | tr -d '\n' > $DIR/.auth_b64
chmod 600 $DIR/.password $DIR/.auth_b64
chown -R root:root $DIR
EOF

adb_dev push "$TMP/setup-env.sh" /data/local/tmp/oo-setup-env.sh >/dev/null
adb_root "sh /data/local/tmp/oo-setup-env.sh && rm -f /data/local/tmp/oo-setup-env.sh"

if pc_running; then
	pc_restart openobserve || adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process start openobserve -p $PC_PORT" >/dev/null 2>&1 || true
	sleep 4
	pc_restart vmagent || adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process start vmagent -p $PC_PORT" >/dev/null 2>&1 || true
	pc_restart otelcol-host || adb_root "XDG_CONFIG_HOME=/data/adb/process-compose/.config TMPDIR=/data/adb/process-compose/tmp $PC_BIN process start otelcol-host -p $PC_PORT" >/dev/null 2>&1 || true
	sleep 3
	adb_root "curl -s -o /dev/null -w %{http_code} --max-time 3 http://127.0.0.1:$OO_PORT/healthz" | grep -qx 200 ||
		warn "openobserve /healthz did not answer 200 yet - check process-compose logs"
	adb_root "curl -s -o /dev/null -w %{http_code} --max-time 3 http://127.0.0.1:$VMA_PORT/health" | grep -qx 200 ||
		warn "vmagent /health did not answer 200 yet - check process-compose logs"
	adb_root "curl -s -o /dev/null -w %{http_code} --max-time 3 http://127.0.0.1:$OTEL_PORT/" | grep -qx 200 ||
		warn "otelcol-host health_check did not answer 200 yet - check process-compose logs"
else
	warn "process-compose is not running - deploy process-compose.yaml to start openobserve, vmagent and otelcol-host"
fi

log "OpenObserve stack deployed: http://observe.home.arpa (127.0.0.1:$OO_PORT, vmagent :$VMA_PORT, otelcol-host :$OTEL_PORT)"

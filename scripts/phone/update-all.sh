#!/data/data/com.termux/files/usr/bin/bash
# Update everything on the phone. Installed by setup-motog8power.
#
# Run from Termux:   ua     (or: updateall)
# From the host:     adb shell su u0_a278 /data/data/com.termux/files/home/bin/ua
#
# Updates: Termux packages, AdGuard Home, Caddy, Glance, waxum, ai-memory, telegram-mcp, Dagu, StatLite, process-compose, Magisk app.
# Restarts: managed via process-compose.
#
# Repo configs (Caddyfile, dns-rewrites.conf, reservations) are applied from
# the host - see scripts/ops/update-all.sh.
#
# GitHub calls: GITHUB_TOKEN (when set) raises the API rate limit; transient
# errors (403 rate limit, 5xx, timeouts) are retried. Configure with
# --retries N / --retry-delay S or UPDATE_HTTP_RETRIES / UPDATE_HTTP_RETRY_DELAY.

set -u
# No `set -e`: every step below is best-effort and reports its own failure,
# so one broken updater must not abort the rest. `pipefail` still catches
# errors hidden at the end of a pipeline.
set -o pipefail

PREFIX=/data/data/com.termux/files/usr
AGH_DIR=/data/adb/adguardhome
CADDY_DIR=/data/adb/caddy
DAGU_DIR=/data/adb/dagu
PC_DIR=/data/adb/process-compose
GH=https://github.com
RETRIES="${UPDATE_HTTP_RETRIES:-3}"
RETRY_DELAY="${UPDATE_HTTP_RETRY_DELAY:-2}"
PATH="$PREFIX/bin:$PATH"
export PATH

log() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
asroot() { su -c "$*"; }
pc() {
	asroot "mkdir -p $PC_DIR/.config/process-compose $PC_DIR/tmp && XDG_CONFIG_HOME=$PC_DIR/.config TMPDIR=$PC_DIR/tmp $PC_DIR/process-compose $*"
}

usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d'; }

while [ $# -gt 0 ]; do
	case "$1" in
	--retries | --retry-delay)
		if [ $# -lt 2 ]; then
			warn "missing value for $1"
			usage >&2
			exit 2
		fi
		if [ "$1" = --retries ]; then RETRIES="$2"; else RETRY_DELAY="$2"; fi
		shift 2
		;;
	--retries=*) RETRIES="${1#*=}" && shift ;;
	--retry-delay=*) RETRY_DELAY="${1#*=}" && shift ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		warn "unknown option: $1"
		usage >&2
		exit 2
		;;
	esac
done
case "$RETRIES" in '' | *[!0-9]*) RETRIES=3 ;; esac
case "$RETRY_DELAY" in '' | *[!0-9]*) RETRY_DELAY=2 ;; esac

for dep in curl tar unzip sed; do
	command -v "$dep" >/dev/null 2>&1 || {
		warn "missing dependency: $dep"
		exit 1
	}
done

TMP="$(mktemp -d "$PREFIX/tmp/phone-update.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# The GitHub token must not show up in `ps`, so curl reads it from a
# 0600 config file instead of a -H argument.
AUTH_CONF="$TMP/curl-auth.conf"
gh_token="${GITHUB_TOKEN:-}"
# Waxum's Android build is a CI artifact, and artifacts download only
# authenticated. The glance installer keeps the host's gh token root-only;
# reuse it when the updater was started without GITHUB_TOKEN.
if [ -z "$gh_token" ]; then
	gh_token="$(asroot "cat /data/adb/glance/github-token" 2>/dev/null)"
fi
if [ -n "$gh_token" ]; then
	(umask 077 && printf 'header = "Authorization: Bearer %s"\n' "$gh_token" >"$AUTH_CONF")
	# A stale or revoked token would 401 every call: probe once and drop it.
	code="$(curl -s -o /dev/null -w '%{http_code}' -m 8 --config "$AUTH_CONF" \
		https://api.github.com/rate_limit || true)"
	if [ "$code" != 200 ]; then
		warn "GitHub token not usable (HTTP ${code:-no response}) - continuing unauthenticated"
		rm -f "$AUTH_CONF"
	fi
fi
unset gh_token

# curl_gh wraps curl with the configured retries and an optional token.
# POSIX on purpose: phone-status starts this through `su u0_a278`, which runs
# it with Android's mksh (the shebang is bypassed) - no bash arrays.
curl_gh() {
	set -- --retry "$RETRIES" --retry-delay "$RETRY_DELAY" --retry-all-errors \
		--retry-max-time "$((RETRIES * (RETRY_DELAY + 10)))" "$@"
	[ -f "$AUTH_CONF" ] && set -- --config "$AUTH_CONF" "$@"
	curl "$@"
}

latest_tag() { # owner/repo -> vX.Y.Z
	curl_gh -fsSL "https://api.github.com/repos/$1/releases/latest" |
		sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

# --- Termux packages -------------------------------------------------------
log "updating Termux packages"
pkg update -y >/dev/null 2>&1 || warn "pkg update failed"
pkg upgrade -y || warn "pkg upgrade failed"

# --- AdGuard Home ----------------------------------------------------------
log "checking AdGuard Home"
agh_cur="$(asroot "$AGH_DIR/AdGuardHome --version" 2>/dev/null | sed -n 's/.*version \(v[0-9][^ ]*\).*/\1/p')"
agh_latest="$(latest_tag AdguardTeam/AdGuardHome)"
if [ -n "$agh_latest" ] && [ "$agh_cur" != "$agh_latest" ]; then
	log "AdGuard Home ${agh_cur:-unknown} -> $agh_latest"
	if curl_gh -fL -o "$TMP/agh.tgz" \
		"$GH/AdguardTeam/AdGuardHome/releases/download/$agh_latest/AdGuardHome_linux_arm64.tar.gz" &&
		(cd "$TMP" && tar xzf agh.tgz); then
		pc process stop adguardhome -p 9001 || pkill -x AdGuardHome || true
		sleep 1
		asroot "cp $TMP/AdGuardHome/AdGuardHome $AGH_DIR/AdGuardHome && chmod 755 $AGH_DIR/AdGuardHome"
		pc process start adguardhome -p 9001 || true
	else
		warn "AdGuard Home download failed"
	fi
else
	log "AdGuard Home up to date (${agh_cur:-unknown})"
fi

# --- Caddy -----------------------------------------------------------------
log "checking Caddy"
caddy_cur="$(asroot "$CADDY_DIR/caddy version" 2>/dev/null | awk '{print $1}')"
caddy_latest="$(latest_tag caddyserver/caddy)"
if [ -n "$caddy_latest" ] && [ "$caddy_cur" != "$caddy_latest" ]; then
	log "Caddy ${caddy_cur:-unknown} -> $caddy_latest"
	asset="caddy_${caddy_latest#v}_linux_arm64.tar.gz"
	if curl_gh -fL -o "$TMP/caddy.tgz" \
		"$GH/caddyserver/caddy/releases/download/$caddy_latest/$asset" &&
		(cd "$TMP" && tar xzf caddy.tgz caddy); then
		pc process stop caddy -p 9001 || pkill -x caddy || true
		sleep 1
		asroot "cp $TMP/caddy $CADDY_DIR/caddy && chmod 755 $CADDY_DIR/caddy"
		pc process start caddy -p 9001 || true
	else
		warn "Caddy download failed"
	fi
else
	log "Caddy up to date (${caddy_cur:-unknown})"
fi

# --- Glance ----------------------------------------------------------------
log "checking Glance"
GLANCE_DIR=/data/adb/glance
if asroot "test -x $GLANCE_DIR/glance"; then
	glance_cur="$(asroot "cat $GLANCE_DIR/VERSION" 2>/dev/null | head -1)"
	glance_latest="$(latest_tag glanceapp/glance)"
	if [ -n "$glance_latest" ] && [ "$glance_cur" != "$glance_latest" ]; then
		log "Glance ${glance_cur:-unknown} -> $glance_latest"
		if curl_gh -fL -o "$TMP/glance.tgz" \
			"$GH/glanceapp/glance/releases/download/$glance_latest/glance-linux-arm64.tar.gz" &&
			(cd "$TMP" && tar xzf glance.tgz glance); then
			pc process stop glance -p 9001 || asroot "pkill -x glance" || true
			sleep 1
			asroot "cp $TMP/glance $GLANCE_DIR/glance && chmod 755 $GLANCE_DIR/glance"
			printf '%s\n' "$glance_latest" >"$TMP/glance-version"
			asroot "cp $TMP/glance-version $GLANCE_DIR/VERSION"
			pc process start glance -p 9001 || true
		else
			warn "Glance download failed"
		fi
	else
		log "Glance up to date (${glance_cur:-unknown})"
	fi
else
	log "Glance not installed - skipping"
fi

# --- waxum -----------------------------------------------------------------
log "checking waxum"
WAXUM_DIR=/data/adb/waxum
if asroot "test -f $WAXUM_DIR/.env"; then
	# Upstream ships no Android release asset: the Android workflow uploads the
	# NDK build as an artifact, so the newest artifact is the newest build.
	art="$(curl_gh -fsSL "https://api.github.com/repos/rodvieirasilva/waxum/actions/artifacts?name=waxum-aarch64-linux-android&per_page=1")"
	art_sha="$(printf '%s' "$art" | sed -n 's/.*"head_sha": *"\([^"]*\)".*/\1/p' | head -1)"
	art_url="$(printf '%s' "$art" | sed -n 's/.*"archive_download_url": *"\([^"]*\)".*/\1/p' | head -1)"
	art_expired="$(printf '%s' "$art" | sed -n 's/.*"expired": *\([a-z]*\).*/\1/p' | head -1)"
	waxum_tag="$(latest_tag rodvieirasilva/waxum)"
	if [ -n "$waxum_tag" ] && [ "$art_sha" = "$(curl_gh -fsSL "https://api.github.com/repos/rodvieirasilva/waxum/commits/$waxum_tag" | sed -n 's/.*"sha": *"\([^"]*\)".*/\1/p' | head -1)" ]; then
		waxum_latest="$waxum_tag"
	elif [ -n "$art_sha" ]; then
		waxum_latest="main-$(printf '%s' "$art_sha" | cut -c1-7)"
	fi
	waxum_cur="$(asroot "cat $WAXUM_DIR/VERSION" 2>/dev/null | head -1)"
	if [ "$art_expired" = true ]; then
		warn "waxum artifact expired - rerun the Android workflow in rodvieirasilva/waxum"
	elif [ -n "${waxum_latest:-}" ] && [ "$waxum_cur" != "$waxum_latest" ]; then
		log "waxum ${waxum_cur:-unknown} -> $waxum_latest"
		if curl_gh -fL -o "$TMP/waxum.zip" "$art_url" &&
			mkdir -p "$TMP/waxum-art" &&
			unzip -o -q "$TMP/waxum.zip" -d "$TMP/waxum-art"; then
			pc process stop waxum -p 9001 || asroot "pkill -x waxum" || true
			sleep 1
			asroot "cp $TMP/waxum-art/waxum $WAXUM_DIR/waxum && chmod 755 $WAXUM_DIR/waxum"
			printf '%s\n' "$waxum_latest" >"$TMP/waxum-version"
			asroot "cp $TMP/waxum-version $WAXUM_DIR/VERSION"
			pc process start waxum -p 9001 || true
		else
			warn "waxum download failed"
		fi
	else
		log "waxum up to date (${waxum_cur:-unknown})"
	fi
else
	log "waxum not installed - skipping"
fi

# --- ai-memory -------------------------------------------------------------
log "checking ai-memory"
AI_MEMORY_DIR=/data/adb/ai-memory
if asroot "test -d $AI_MEMORY_DIR"; then
	am_cur="$(asroot "cat $AI_MEMORY_DIR/VERSION" 2>/dev/null | head -1)"
	am_latest="$(latest_tag akitaonrails/ai-memory)"
	am_asset=ai-memory-android-aarch64.tar.gz
	if [ -n "$am_latest" ] && [ "$am_cur" != "$am_latest" ]; then
		log "ai-memory ${am_cur:-unknown} -> $am_latest"
		am_url="$GH/akitaonrails/ai-memory/releases/download/$am_latest"
		if curl_gh -fL -o "$TMP/$am_asset" "$am_url/$am_asset" &&
			curl_gh -fsSL -o "$TMP/$am_asset.sha256" "$am_url/$am_asset.sha256"; then
			am_ok=1
			if command -v sha256sum >/dev/null 2>&1; then
				(cd "$TMP" && sha256sum -c "$am_asset.sha256" >/dev/null) || am_ok=0
			fi
			if [ "$am_ok" = 1 ] && mkdir -p "$TMP/am" &&
				tar xzf "$TMP/$am_asset" -C "$TMP/am"; then
				pc process stop ai-memory -p 9001 || asroot "pkill -x ai-memory" || true
				sleep 1
				asroot "cp $TMP/am/ai-memory $AI_MEMORY_DIR/ai-memory && chmod 755 $AI_MEMORY_DIR/ai-memory"
				printf '%s\n' "$am_latest" >"$TMP/am-version"
				asroot "cp $TMP/am-version $AI_MEMORY_DIR/VERSION"
				pc process start ai-memory -p 9001 || true
			else
				warn "ai-memory install failed (checksum or extract)"
			fi
		else
			warn "ai-memory download failed"
		fi
	else
		log "ai-memory up to date (${am_cur:-unknown})"
	fi
else
	log "ai-memory not installed - skipping"
fi

# --- telegram-mcp ----------------------------------------------------------
log "checking telegram-mcp"
# The service lives in root-only /data/adb (UBack backs it up), so the update
# runs through su. $HOME is not reliable here: the updater may be started by
# phone-status via `su u0_a278`, which keeps the caller's HOME (usually /).
TG_DIR=/data/adb/telegram-mcp
if asroot "test -d $TG_DIR/.git"; then
	if asroot "cd $TG_DIR && PATH=$PATH HOME=$TG_DIR git -c safe.directory=$TG_DIR pull --ff-only -q && PATH=$PATH HOME=$TG_DIR ANDROID_API_LEVEL=30 uv sync -q"; then
		pc process restart telegram-mcp -p 9001 || true
		log "telegram-mcp updated and restarted"
	else
		warn "telegram-mcp update failed"
	fi
else
	log "telegram-mcp not installed - skipping"
fi

# --- Dagu ------------------------------------------------------------------
log "checking Dagu"
if asroot "test -x $DAGU_DIR/dagu"; then
	dagu_cur="v$(asroot "$DAGU_DIR/dagu version" 2>/dev/null | head -1 | sed 's/^v//')"
	dagu_latest="$(latest_tag dagu-org/dagu)"
	if [ -n "$dagu_latest" ] && [ "$dagu_cur" != "$dagu_latest" ]; then
		log "Dagu ${dagu_cur:-unknown} -> $dagu_latest"
		asset="dagu_${dagu_latest#v}_linux_arm64.tar.gz"
		if curl_gh -fL -o "$TMP/dagu.tgz" \
			"$GH/dagu-org/dagu/releases/download/$dagu_latest/$asset" &&
			(cd "$TMP" && tar xzf dagu.tgz dagu); then
			pc process stop dagu -p 9001 || true
			sleep 1
			asroot "cp $TMP/dagu $DAGU_DIR/dagu && chmod 755 $DAGU_DIR/dagu"
			pc process start dagu -p 9001 || true
		else
			warn "Dagu download failed"
		fi
	else
		log "Dagu up to date (${dagu_cur:-unknown})"
	fi
fi

# --- StatLite --------------------------------------------------------------
log "checking StatLite"
STATLITE_DIR=/data/adb/statlite
if asroot "test -x $STATLITE_DIR/statlite"; then
	sl_cur="$(asroot "cat $STATLITE_DIR/VERSION" 2>/dev/null | head -1)"
	sl_latest="$(latest_tag PVRLabs/statlite)"
	if [ -n "$sl_latest" ] && [ "$sl_cur" != "$sl_latest" ]; then
		log "StatLite ${sl_cur:-unknown} -> $sl_latest"
		sl_asset="statlite_${sl_latest#v}_linux_arm64.tar.gz"
		sl_url="$GH/PVRLabs/statlite/releases/download/$sl_latest"
		if curl_gh -fL -o "$TMP/$sl_asset" "$sl_url/$sl_asset" &&
			curl_gh -fsSL -o "$TMP/$sl_asset.sha256" "$sl_url/$sl_asset.sha256"; then
			sl_ok=1
			if command -v sha256sum >/dev/null 2>&1; then
				(cd "$TMP" && sha256sum -c "$sl_asset.sha256" >/dev/null) || sl_ok=0
			fi
			if [ "$sl_ok" = 1 ] && (cd "$TMP" && tar xzf "$sl_asset" statlite); then
				pc process stop statlite -p 9001 || asroot "pkill -x statlite" || true
				sleep 1
				asroot "cp $TMP/statlite $STATLITE_DIR/statlite && chmod 755 $STATLITE_DIR/statlite"
				printf '%s\n' "$sl_latest" >"$TMP/sl-version"
				asroot "cp $TMP/sl-version $STATLITE_DIR/VERSION"
				pc process start statlite -p 9001 || true
			else
				warn "StatLite install failed (checksum or extract)"
			fi
		else
			warn "StatLite download failed"
		fi
	else
		log "StatLite up to date (${sl_cur:-unknown})"
	fi
fi

# --- process-compose -------------------------------------------------------
log "checking process-compose"
if asroot "test -x $PC_DIR/process-compose"; then
	pc_cur="v$(pc version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
	pc_latest="$(latest_tag F1bonacc1/process-compose)"
	if [ -n "$pc_latest" ] && [ "$pc_cur" != "$pc_latest" ]; then
		log "process-compose ${pc_cur:-unknown} -> $pc_latest"
		if curl_gh -fL -o "$TMP/pc.tgz" \
			"$GH/F1bonacc1/process-compose/releases/download/$pc_latest/process-compose_linux_arm64.tar.gz" &&
			(cd "$TMP" && tar xzf pc.tgz process-compose); then
			asroot "cp $TMP/process-compose $PC_DIR/process-compose.new && chmod 755 $PC_DIR/process-compose.new && mv $PC_DIR/process-compose.new $PC_DIR/process-compose && sh /data/adb/service.d/80-process-compose.sh"
		else
			warn "process-compose download failed"
		fi
	else
		log "process-compose up to date (${pc_cur:-unknown})"
	fi
fi

# --- Magisk app ------------------------------------------------------------
log "checking Magisk"
magisk_cur="$(asroot "/system/xbin/magisk -v" 2>/dev/null | cut -d: -f1)"
magisk_latest="$(latest_tag topjohnwu/Magisk | sed 's/^v//')"
if [ -n "$magisk_latest" ] && [ "$magisk_cur" != "$magisk_latest" ]; then
	log "Magisk $magisk_cur -> $magisk_latest (app only - the core needs boot flashing)"
	if curl_gh -fL -o "$TMP/magisk.apk" \
		"$GH/topjohnwu/Magisk/releases/download/v$magisk_latest/Magisk-v$magisk_latest.apk"; then
		asroot "pm install -r $TMP/magisk.apk" || warn "Magisk app install failed"
	else
		warn "Magisk download failed"
	fi
else
	log "Magisk up to date (${magisk_cur:-unknown})"
fi

# --- Status ----------------------------------------------------------------
log "status"
asroot "ss -tln | grep -E ':(22|53|80|443|3000|8022|8088|8443|853|9001) ' | sort"

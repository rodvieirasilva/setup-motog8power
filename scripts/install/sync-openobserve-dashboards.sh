#!/usr/bin/env bash
# Sync all OpenObserve v8 dashboard JSON files in openobserve/dashboards/ to
# the phone's OpenObserve instance, ensure each has a no-login public link
# ("glance-public"), and push the resulting slugs to /data/adb/glance/.env
# (and local gitignored .env) so Glance links work without logging in.
#
# Usage: ./scripts/install/sync-openobserve-dashboards.sh

source "$(dirname "$0")/../lib.sh"

require_cmd curl jq

DASH_DIR="$REPO_ROOT/openobserve/dashboards"
[[ -d "$DASH_DIR" ]] || die "missing $DASH_DIR"

OO_URL="${OPENOBSERVE_URL:-http://observe.home.arpa}"
OO_USER="${OPENOBSERVE_USER:-admin@local.arpa}"
OO_PASS="${OPENOBSERVE_PASSWORD:-}"

if [[ -z "$OO_PASS" ]]; then
	connect
	OO_USER="$(adb_root "sed -n 's/^ZO_ROOT_USER_EMAIL=//p' /data/adb/openobserve/.env | head -1" | tr -d '\r')"
	OO_PASS="$(adb_root "sed -n 's/^ZO_ROOT_USER_PASSWORD=//p' /data/adb/openobserve/.env | head -1" | tr -d '\r')"
fi
[[ -n "$OO_PASS" ]] || die "OPENOBSERVE_PASSWORD not set in .env / ~/.credentials or on phone"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Keep credentials out of process args.
AUTH_CONF="$TMP/curl-auth.conf"
(
	umask 077
	printf 'user = "%s:%s"\n' "$OO_USER" "$OO_PASS" >"$AUTH_CONF"
)

existing="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/dashboards")"

# Remove superseded legacy starter dashboard if still present.
legacy_id="$(printf '%s' "$existing" | jq -r '.dashboards[] | (.v8 // .v7 // .v6 // .v5) | select(. != null and .title == "Homelab Overview") | .dashboardId' | head -1)"
if [[ -n "$legacy_id" ]]; then
	log "removing legacy dashboard 'Homelab Overview' ($legacy_id)"
	curl -fsSL -X DELETE --config "$AUTH_CONF" "$OO_URL/api/default/dashboards/$legacy_id?folder=default" >/dev/null || true
	existing="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/dashboards")"
fi

shopt -s nullglob
files=("$DASH_DIR"/*.json)
[[ "${#files[@]}" -gt 0 ]] || die "no dashboard JSON files in $DASH_DIR"

PUB_ENV="$TMP/openobserve-pub.env"
(umask 077 && : >"$PUB_ENV")

env_key_for_file() {
	case "$(basename "$1")" in
	01-*) echo "OPENOBSERVE_PUB_HOMELAB" ;;
	02-*) echo "OPENOBSERVE_PUB_CADDY" ;;
	03-*) echo "OPENOBSERVE_PUB_APPS" ;;
	04-*) echo "OPENOBSERVE_PUB_ENGINE" ;;
	05-*) echo "OPENOBSERVE_PUB_INFRA" ;;
	*) echo "" ;;
	esac
}

for f in "${files[@]}"; do
	title="$(jq -r '.title' "$f")"
	cur_id="$(printf '%s' "$existing" | jq -r --arg t "$title" '.dashboards[] | select((.v8 // .v7 // .v6 // .v5) != null and (.v8 // .v7 // .v6 // .v5).title == $t) | (.v8 // .v7 // .v6 // .v5).dashboardId' | head -1)"
	cur_hash="$(printf '%s' "$existing" | jq -r --arg t "$title" '.dashboards[] | select((.v8 // .v7 // .v6 // .v5) != null and (.v8 // .v7 // .v6 // .v5).title == $t) | .hash // empty' | head -1)"
	if [[ -n "$cur_id" ]]; then
		log "updating dashboard '$title' ($cur_id) from $(basename "$f")"
		jq --arg id "$cur_id" '.dashboardId = $id' "$f" >"$TMP/payload.json"
		code="$(curl -s -o "$TMP/resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$TMP/payload.json" \
			"$OO_URL/api/default/dashboards/$cur_id?folder=default&hash=$cur_hash")"
		dash_id="$cur_id"
	else
		log "creating dashboard '$title' from $(basename "$f")"
		code="$(curl -s -o "$TMP/resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$f" \
			"$OO_URL/api/default/dashboards?folder=default")"
		dash_id="$(jq -r '(.v8 // .v7 // .v6 // .v5).dashboardId // empty' "$TMP/resp.txt")"
	fi
	if [[ "$code" != "200" && "$code" != "201" ]]; then
		die "failed syncing '$title' (HTTP $code): $(head -c 300 "$TMP/resp.txt")"
	fi

	# Ensure a no-login public link exists for this dashboard.
	env_key="$(env_key_for_file "$f")"
	if [[ -n "$env_key" && -n "$dash_id" ]]; then
		links="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/dashboards/$dash_id/public_links")"
		slug="$(printf '%s' "$links" | jq -r '(.list // .)[] | select(.name == "glance-public" and .enabled == true) | .slug' | head -1)"
		if [[ -z "$slug" ]]; then
			frozen="$(jq -c '(.variables.list // []) | map({(.name): ".*"}) | add // {}' "$f")"
			jq -n --argjson fv "$frozen" '{
				name: "glance-public",
				visibility: "public",
				refresh_secs: 60,
				frozen_variables: $fv,
				time_range: {
					default: {type: "relative", secs: 3600},
					ranges: [
						{type: "relative", secs: 900},
						{type: "relative", secs: 3600},
						{type: "relative", secs: 21600},
						{type: "relative", secs: 86400}
					]
				}
			}' >"$TMP/link.json"
			lcode="$(curl -s -o "$TMP/link-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/link.json" \
				"$OO_URL/api/default/dashboards/$dash_id/public_links")"
			if [[ "$lcode" != "200" && "$lcode" != "201" ]]; then
				die "failed creating public link for '$title' (HTTP $lcode): $(head -c 300 "$TMP/link-resp.txt")"
			fi
			slug="$(jq -r '.slug // empty' "$TMP/link-resp.txt")"
			log "created public link for '$title'"
		else
			log "reusing existing public link for '$title'"
		fi
		[[ -n "$slug" ]] && printf '%s=%s\n' "$env_key" "$slug" >>"$PUB_ENV"
	fi
done

# Sync public link slugs to local gitignored .env and phone /data/adb/glance/.env.
if [[ -s "$PUB_ENV" ]]; then
	if [[ -f "$ENV_FILE" ]]; then
		grep -v '^OPENOBSERVE_PUB_' "$ENV_FILE" >"$TMP/local.env" || true
		cat "$PUB_ENV" >>"$TMP/local.env"
		(umask 077 && mv "$TMP/local.env" "$ENV_FILE")
		chmod 600 "$ENV_FILE"
	fi

	connect
	adb_dev push "$PUB_ENV" /data/local/tmp/oo-pub.env >/dev/null
	cat >"$TMP/merge-glance-env.sh" <<'EOF'
#!/system/bin/sh
set -e
mkdir -p /data/adb/glance
touch /data/adb/glance/.env
grep -v '^OPENOBSERVE_PUB_' /data/adb/glance/.env > /data/adb/glance/.env.tmp 2>/dev/null || true
cat /data/local/tmp/oo-pub.env >> /data/adb/glance/.env.tmp
mv /data/adb/glance/.env.tmp /data/adb/glance/.env
chmod 600 /data/adb/glance/.env
chown root:root /data/adb/glance/.env
rm -f /data/local/tmp/oo-pub.env
EOF
	adb_dev push "$TMP/merge-glance-env.sh" /data/local/tmp/merge-glance-env.sh >/dev/null
	adb_root "sh /data/local/tmp/merge-glance-env.sh && rm -f /data/local/tmp/merge-glance-env.sh"
	if pc_running; then
		pc_restart glance || true
	fi
	log "updated Glance public dashboard slugs in /data/adb/glance/.env and restarted Glance"
fi

log "synced ${#files[@]} OpenObserve dashboards -> $OO_URL/web/dashboards"

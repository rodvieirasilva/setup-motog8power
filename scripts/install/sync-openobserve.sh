#!/usr/bin/env bash
# Sync ALL OpenObserve as-code resources to the Moto G8 Power instance:
#   1. All v8 dashboards in openobserve/dashboards/*.json
#   2. No-login public links for Glance (/data/adb/glance/.env + local .env)
#   3. Alert template(s) in openobserve/alerts/templates/*.json
#   4. Waxum WhatsApp alert destination (credentials from .env / ~/.credentials)
#   5. All alert rules in openobserve/alerts/rules/*.json
#   6. VRL functions & realtime ingest pipelines in openobserve/pipelines/
#
# Idempotent: safe to run on a fresh install or repeatedly after edits.
# Usage: ./scripts/install/sync-openobserve.sh

source "$(dirname "$0")/../lib.sh"

require_cmd curl jq

DASH_DIR="$REPO_ROOT/openobserve/dashboards"
ALERT_TPL_DIR="$REPO_ROOT/openobserve/alerts/templates"
ALERT_RULE_DIR="$REPO_ROOT/openobserve/alerts/rules"
PIPE_DIR="$REPO_ROOT/openobserve/pipelines"
FUNC_DIR="$PIPE_DIR/functions"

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

# --- 1. Dashboards + no-login public links -----------------------------------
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
	06-*) echo "OPENOBSERVE_PUB_UPTIME" ;;
	07-*) echo "OPENOBSERVE_PUB_ANALYTICS" ;;
	*) echo "" ;;
	esac
}

# Values to freeze into a public link for each dashboard variable: every option
# value the variable offers right now, merged with whatever an existing link
# already froze (grow-only, so a temporarily offline host is not lost).
# OpenObserve regex-escapes a variable value inside =~"..." unless it is a real
# option value, so freezing ".*" makes every panel match nothing.
frozen_variables() {
	local file="$1" prev="${2:-{\}}" name qtype stream field value vals
	local start_us end_us
	start_us="$(($(date +%s) * 1000000 - 3600 * 1000000))"
	end_us="$(($(date +%s) * 1000000))"
	while IFS=$'\t' read -r name qtype stream field value; do
		vals='[]'
		if [[ -n "$stream" && -n "$field" ]]; then
			if [[ "$qtype" == "promql" ]]; then
				vals="$(curl -fsSL --config "$AUTH_CONF" --get \
					--data-urlencode "query=count by ($field) ($stream)" \
					"$OO_URL/api/default/prometheus/api/v1/query" 2>/dev/null |
					jq -c --arg f "$field" '[.data.result[].metric[$f]] | map(select(. != null and . != ""))' 2>/dev/null)" || vals='[]'
			else
				vals="$(curl -fsSL --config "$AUTH_CONF" -H 'Content-Type: application/json' \
					--data "{\"query\":{\"sql\":\"SELECT DISTINCT \\\"$field\\\" AS v FROM \\\"$stream\\\"\",\"start_time\":$start_us,\"end_time\":$end_us,\"from\":0,\"size\":200}}" \
					"$OO_URL/api/default/_search?type=logs" 2>/dev/null |
					jq -c '[.hits[].v] | map(select(. != null and . != ""))' 2>/dev/null)" || vals='[]'
			fi
		fi
		if [[ "$(jq -r 'length' <<<"$vals" 2>/dev/null || echo 0)" == "0" && -n "$value" && "$value" != ".*" ]]; then
			vals="$(jq -cn --arg v "$value" '[$v]')"
		fi
		printf '%s\t%s\n' "$name" "$vals"
	done < <(jq -r '(.variables.list // [])[] | [.name, (.query_data.query_type // "sql"), (.query_data.stream // ""), (.query_data.field // ""), (.value // "" | tostring)] | @tsv' "$file") |
		jq -Rn --argjson prev "$prev" '
			def values: if type == "array" then . else [.] end;
			def clean: values | map(select(. != null and . != "" and . != ".*"));
			[inputs | split("\t") | {(.[0]): ((($prev[.[0]] // []) | clean) + (.[1] | fromjson) | unique)}]
			| add // {}'
}

for f in "${files[@]}"; do
	title="$(jq -r '.title' "$f")"
	cur_id="$(printf '%s' "$existing" | jq -r --arg t "$title" '.dashboards[] | select((.v8 // .v7 // .v6 // .v5) != null and (.v8 // .v7 // .v6 // .v5).title == $t) | (.v8 // .v7 // .v6 // .v5).dashboardId' | head -1)"
	cur_hash="$(printf '%s' "$existing" | jq -r --arg t "$title" '.dashboards[] | select((.v8 // .v7 // .v6 // .v5) != null and (.v8 // .v7 // .v6 // .v5).title == $t) | .hash // empty' | head -1)"
	if [[ -n "$cur_id" ]]; then
		log "updating dashboard '$title' ($cur_id)"
		jq --arg id "$cur_id" '.dashboardId = $id' "$f" >"$TMP/payload.json"
		code="$(curl -s -o "$TMP/resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$TMP/payload.json" \
			"$OO_URL/api/default/dashboards/$cur_id?folder=default&hash=$cur_hash")"
		dash_id="$cur_id"
	else
		log "creating dashboard '$title'"
		code="$(curl -s -o "$TMP/resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$f" \
			"$OO_URL/api/default/dashboards?folder=default")"
		dash_id="$(jq -r '(.v8 // .v7 // .v6 // .v5).dashboardId // empty' "$TMP/resp.txt")"
	fi
	if [[ "$code" != "200" && "$code" != "201" ]]; then
		die "failed syncing '$title' (HTTP $code): $(head -c 300 "$TMP/resp.txt")"
	fi

	env_key="$(env_key_for_file "$f")"
	if [[ -n "$env_key" && -n "$dash_id" ]]; then
		links="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/dashboards/$dash_id/public_links")"
		link="$(printf '%s' "$links" | jq -c '(.list // .)[] | select(.name == "glance-public")' | head -1)"
		prev_frozen="$(printf '%s' "${link:-null}" | jq -c '(.frozen_variables) // {}')"
		frozen="$(frozen_variables "$f" "$prev_frozen")"
		if [[ -n "$link" ]]; then
			link_id="$(jq -r '.id' <<<"$link")"
			jq -n --argjson l "$link" --argjson fv "$frozen" '{
				name: $l.name,
				visibility: "public",
				time_range: $l.time_range,
				frozen_variables: $fv,
				refresh_secs: ($l.refresh_secs // 60),
				expires_at: ($l.expires_at // null)
			}' >"$TMP/link.json"
			lcode="$(curl -s -o "$TMP/link-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/link.json" \
				"$OO_URL/api/default/dashboards/$dash_id/public_links/$link_id")"
			if [[ "$lcode" != "200" ]]; then
				warn "updating public link for '$title' returned HTTP $lcode: $(head -c 200 "$TMP/link-resp.txt")"
			else
				log "updated public link for '$title' (frozen values: $(jq -c 'map_values(length)' <<<"$frozen"))"
			fi
		else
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
			log "created public link for '$title'"
		fi
		slug="$(jq -r '.slug // empty' "$TMP/link-resp.txt" | head -1)"
		[[ -n "$slug" ]] && printf '%s=%s\n' "$env_key" "$slug" >>"$PUB_ENV"
	fi
done

# --- 2. Sync Glance public dashboard slugs -----------------------------------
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

# --- 3. Alert templates + Waxum WhatsApp destination -------------------------
waxum_token="${WAXUM_SUPERADMIN_TOKEN:-}"
waxum_group="${WAXUM_ALERT_GROUP:-${MAIL_ALERT_GROUP:-}}"
waxum_session="${WAXUM_SESSION:-rodrigo}"
if [[ -z "$waxum_group" ]]; then
	connect
	waxum_group="$(adb_root "cat /data/adb/mailbackup/bin/alert-send.sh" 2>/dev/null | sed -n 's/.*MAIL_ALERT_GROUP:-\([^}]*\)}.*/\1/p' | head -1 | tr -d '\r')"
fi

if [[ -d "$ALERT_TPL_DIR" && -n "$waxum_group" ]]; then
	for tf in "$ALERT_TPL_DIR"/*.json; do
		tname="$(jq -r '.name' "$tf")"
		sed "s|__WAXUM_ALERT_GROUP__|$waxum_group|g" "$tf" >"$TMP/tpl.json"
		tcode="$(curl -s -o "$TMP/tpl-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$TMP/tpl.json" \
			"$OO_URL/api/default/alerts/templates")"
		if [[ "$tcode" == "400" || "$tcode" == "409" ]]; then
			tcode="$(curl -s -o "$TMP/tpl-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/tpl.json" \
				"$OO_URL/api/default/alerts/templates/$tname")"
		fi
		if [[ "$tcode" != "200" && "$tcode" != "201" ]]; then
			warn "alert template '$tname' sync returned HTTP $tcode: $(head -c 200 "$TMP/tpl-resp.txt")"
		else
			log "synced alert template '$tname'"
		fi
	done
fi

if [[ -n "$waxum_token" && -n "$waxum_group" && -d "$ALERT_TPL_DIR" ]]; then
	for tf in "$ALERT_TPL_DIR"/*.json; do
		dname="$(jq -r '.name' "$tf")"
		jq -n \
			--arg name "$dname" \
			--arg url "http://127.0.0.1:3451/api/v1/sessions/$waxum_session/messages/text" \
			--arg auth "Bearer $waxum_token" \
			'{
				name: $name,
				type: "http",
				url: $url,
				method: "post",
				template: $name,
				output_format: "json",
				skip_tls_verify: false,
				headers: {
					"Authorization": $auth,
					"Content-Type": "application/json"
				}
			}' >"$TMP/dest.json"
		dcode="$(curl -s -o "$TMP/dest-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
			-H 'Content-Type: application/json' \
			--data-binary @"$TMP/dest.json" \
			"$OO_URL/api/default/alerts/destinations")"
		if [[ "$dcode" == "400" || "$dcode" == "409" ]]; then
			dcode="$(curl -s -o "$TMP/dest-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/dest.json" \
				"$OO_URL/api/default/alerts/destinations/$dname")"
		fi
		if [[ "$dcode" != "200" && "$dcode" != "201" ]]; then
			warn "destination '$dname' sync returned HTTP $dcode: $(head -c 200 "$TMP/dest-resp.txt")"
		else
			log "synced alert destination '$dname'"
		fi
	done
else
	warn "WAXUM_SUPERADMIN_TOKEN or WAXUM_ALERT_GROUP unavailable - skipping waxum destinations"
fi

# --- 4. Alert rules ----------------------------------------------------------
if [[ -d "$ALERT_RULE_DIR" ]]; then
	existing_alerts="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/v2/default/alerts")"
	rule_files=("$ALERT_RULE_DIR"/*.json)
	for rf in "${rule_files[@]}"; do
		aname="$(jq -r '.name' "$rf")"
		aid="$(printf '%s' "$existing_alerts" | jq -r --arg n "$aname" '(.list // .)[] | select(.name == $n) | .alert_id // .id // empty' | head -1)"
		if [[ -n "$aid" ]]; then
			log "updating alert '$aname' ($aid)"
			acode="$(curl -s -o "$TMP/alert-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$rf" \
				"$OO_URL/api/v2/default/alerts/$aid?folder=default")"
		else
			log "creating alert '$aname'"
			acode="$(curl -s -o "$TMP/alert-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$rf" \
				"$OO_URL/api/v2/default/alerts?folder=default")"
		fi
		if [[ "$acode" != "200" && "$acode" != "201" ]]; then
			warn "alert '$aname' sync returned HTTP $acode: $(head -c 250 "$TMP/alert-resp.txt")"
		fi
	done
fi

# --- 5. VRL functions & realtime ingest pipelines ----------------------------
if [[ -d "$FUNC_DIR" ]]; then
	existing_funcs="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/functions")"
	for ff in "$FUNC_DIR"/*.vrl; do
		[[ -f "$ff" ]] || continue
		fname="$(basename "$ff" .vrl)"
		jq -n --arg name "$fname" --rawfile fn "$ff" \
			'{name: $name, function: $fn, trans_type: 0}' >"$TMP/func.json"
		if printf '%s' "$existing_funcs" | jq -e --arg n "$fname" '(.list // .)[] | select(.name == $n)' >/dev/null 2>&1; then
			log "updating VRL function '$fname'"
			fcode="$(curl -s -o "$TMP/func-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/func.json" \
				"$OO_URL/api/default/functions/$fname")"
		else
			log "creating VRL function '$fname'"
			fcode="$(curl -s -o "$TMP/func-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/func.json" \
				"$OO_URL/api/default/functions")"
		fi
		if [[ "$fcode" != "200" && "$fcode" != "201" ]]; then
			warn "VRL function '$fname' sync returned HTTP $fcode: $(head -c 250 "$TMP/func-resp.txt")"
		fi
	done
fi

if [[ -d "$PIPE_DIR" ]]; then
	existing_pipes="$(curl -fsSL --config "$AUTH_CONF" "$OO_URL/api/default/pipelines")"
	for pf in "$PIPE_DIR"/*.json; do
		[[ -f "$pf" ]] || continue
		pname="$(jq -r '.name' "$pf")"
		pid="$(printf '%s' "$existing_pipes" | jq -r --arg n "$pname" '(.list // .)[] | select(.name == $n) | .pipeline_id // .id // empty' | head -1)"
		if [[ -n "$pid" ]]; then
			pver="$(printf '%s' "$existing_pipes" | jq -r --arg n "$pname" '(.list // .)[] | select(.name == $n) | .version // 0' | head -1)"
			jq --arg id "$pid" --argjson ver "$pver" '. + {pipeline_id: $id, version: $ver}' "$pf" >"$TMP/pipe.json"
			log "updating pipeline '$pname' ($pid)"
			pcode="$(curl -s -o "$TMP/pipe-resp.txt" -w '%{http_code}' -X PUT --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$TMP/pipe.json" \
				"$OO_URL/api/default/pipelines")"
		else
			log "creating pipeline '$pname'"
			pcode="$(curl -s -o "$TMP/pipe-resp.txt" -w '%{http_code}' -X POST --config "$AUTH_CONF" \
				-H 'Content-Type: application/json' \
				--data-binary @"$pf" \
				"$OO_URL/api/default/pipelines")"
		fi
		if [[ "$pcode" != "200" && "$pcode" != "201" ]]; then
			warn "pipeline '$pname' sync returned HTTP $pcode: $(head -c 250 "$TMP/pipe-resp.txt")"
		fi
	done
fi

log "OpenObserve as-code sync complete (${#files[@]} dashboards + alerts + pipelines) -> $OO_URL"

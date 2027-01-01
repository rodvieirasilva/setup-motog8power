# OpenObserve homelab stack (Moto G8 Power)

As-code configuration for OpenObserve, vmagent and otelcol-host on the phone.

## Files

| File | Purpose |
| --- | --- |
| `env.defaults` | Non-secret OpenObserve env defaults (deployed to `/data/adb/openobserve/env.defaults`, sourced before `.env`) |
| `otelcol.yaml` | OTel Collector config: hostmetrics/httpcheck, `homelab_logs` filelog (process-compose + battery-guard), OTLP relay |
| `vmagent.yaml` | Prometheus scrape config for LAN `/metrics` endpoints |
| `pipelines/functions/parse_homelab_logs.vrl` | VRL ingest function attached to `homelab_logs` by the `homelab_logs_enrichment` realtime pipeline |
| `dashboards/*.json` | v8 dashboards synced by `scripts/install/sync-openobserve.sh` |
| `alerts/*.json` | Alert templates, destinations and rules synced by `sync-openobserve.sh` |

Deploy binaries/configs with `./scripts/install/install-openobserve.sh --config-only` and
sync dashboards/links/alerts/functions/pipelines with
`./scripts/install/sync-openobserve.sh`.

## VRL parser (`parse_homelab_logs.vrl`)

The parser runs on every log record in `homelab_logs` and keeps `.body` as the clean
human-readable message. `logger`, `level`, `message`/`body` and the normalised MDC
facets (`request_id`, `trace_id`, `span_id`, `http_*`, `duration_ms`, `remote_ip`,
`session`, `session_id`, `event`, `page`, `source_file`, ...) are extracted per format:

1. **JSON structured logs** - keeps the existing explicit mappings (`level`, `logger`,
   `msg`/`message`, `request_id`, `trace_id`, `span_id`, `method`/`route`/`uri`/
   `status`/`duration_ms`/`remote_ip`/`instance`/`error`/`retry_in`, nested `request.*`)
   and additionally copies **every scalar top-level JSON field** onto the event.
   Field names are lowercased and normalised to `[a-z0-9_]` (dots/dashes/spaces become
   `_`, runs collapsed, leading/trailing `_` trimmed). Reserved/conflicting keys
   (`process`, `level`, `logger`, `message`, `msg`, `body`, `stream`, `log_stream`,
   `replica`, `request`, and any leading-`_` OpenObserve field) are skipped. Nested
   `exception.{type,message,stacktrace}` becomes `exception_type`,
   `exception_message`, `exception_stacktrace`. Objects/arrays/null are ignored.
   `http_host` is only mapped from explicit HTTP Host fields (`http_host`,
   `http.host`, `httpHost`, `host_header`, `request.host`, `request.headers.host`);
   a generic top-level `host` is the machine name and stays in `host`.
2. **vmagent TSV** - `timestamp<TAB>level<TAB>caller.go:line<TAB>message`.
3. **Rust tracing with span** - `timestamp LEVEL span{k=v}: target::module: message k=v`.
4. **Rust tracing standard** (waxum, ai-memory) -
   `timestamp LEVEL target::module: message key=value`. Recognised trailing pairs are
   mapped (`session`/`session_id`, `event`, `page`, `source`, `scope`, `error`, ...);
   unrecognised `key=value` text stays in the message instead of truncating it. Waxum's
   `waxum::event` message is embedded JSON, from which `event` and `session_id` are lifted.
5. **Go slog/logfmt** (dagu) - `time=... level=INFO msg="..." dag=... scheduleType=...`.
6. **picoclaw zerolog** - `HH:MM:SS INF component file.go:line > message k=v`.
7. **AdGuard Home / tailscaled** - `[comp] YYYY/MM/DD HH:MM:SS [level] message`;
   when there is no `[comp]`, the leading `component:` from the message becomes `logger`.
8. **Python/Uvicorn access log** - `INFO: ip:port - "GET /mcp HTTP/1.1" 401 ...`
   (extracts `remote_ip`, `http_method`, `http_uri`, `http_status`).
9. **Python logging** (telegram-mcp) -
   `YYYY-MM-DD HH:MM:SS,mmm [ERROR] logger - message`.
10. **MCP/Rich Python logging** (telegram-mcp) -
    `[MM/DD/YY HH:MM:SS] INFO     message    file.py:line` or the indented continuation
    form; `logger` is the source file name and `source_file` keeps `file.py:line`.
11. **Vaultwarden/Rocket logger** -
    `[YYYY-MM-DD HH:MM:SS.mmm][target][LEVEL] message` (and the two-bracket form);
    note Vaultwarden only writes this extended format when `EXTENDED_LOGGING=true`.
12. **battery-guard script log** -
    `YYYY-MM-DD HH:MM:SS suspend charging (cap=70% temp=358)`; extracts `battery_cap`
    and `battery_temp`. `filelog/battery_guard` in `otelcol.yaml` tails
    `/data/adb/battery-guard.log` and tags the process as `battery-guard`.
13. **Fallback** - clean ANSI/control chars and fix process-compose's false `error`
    level for stderr streams that do not look like errors.

stderr streams from process-compose are initially tagged `level=error`, so every
recognised branch sets the real level from the line itself; the final step normalises
level aliases (`warning`/`wrn` -> `warn`, `err` -> `error`, `critical`/`crit`/`ftl` ->
`fatal`, `inf` -> `info`, `dbg` -> `debug`, `trc` -> `trace`).

## CORS for browser RUM

`ZO_CORS_ALLOWED_ORIGINS` in `env.defaults` lists the extra browser origins allowed
to post to `/rum/v1/default/rum` (beyond OpenObserve's `ZO_WEB_URL`):

```
ZO_CORS_ALLOWED_ORIGINS=http://192.168.15.8:9697,http://localhost:9697,http://127.0.0.1:9697,http://127.0.0.1:18081,http://192.168.15.188:18081,http://processes.home.arpa
```

It is read by OpenObserve at startup and can be overridden in the root-only phone
`/data/adb/openobserve/.env` (sourced after `env.defaults`).

## Dashboards

`07-homelab-applications.json` ("Homelab Applications (Logs, Errors & RUM)") has three
tabs: Applications & RUM Overview, Application Logs & Errors, and Browser RUM & Logs.
SQL panels keep `fields.x`/`fields.y` populated with one `{label,column,alias}` entry per
selected column (OpenObserve requires this to render SQL panels). Its public link slug
is stored in `OPENOBSERVE_PUB_ANALYTICS` by `sync-openobserve.sh`.

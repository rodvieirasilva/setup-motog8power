#!/system/bin/sh
# Emit a StatLite Metrics v1 JSON snapshot for a Dagu DAG run.
#
# Usage:
#   statlite-emit.sh <dag-name> <ok|fail> [duration_seconds]
#   statlite-emit.sh --seed   # seed snapshots for all DAGs from Dagu's local API
#
# Writes atomically to /data/adb/dagu/metrics/<dag-name>.json so Caddy
# (127.0.0.1:9095) can serve it to StatLite (type: statlite-metrics).
# Also callable from any bash step in a DAG script.

set -eu

PY=/data/data/com.termux/files/usr/bin/python3
METRICS_DIR="${DAGU_METRICS_DIR:-/data/adb/dagu/metrics}"
DAGU_API="${DAGU_API_URL:-http://127.0.0.1:8088/api/v1/dags}"

mkdir -p "$METRICS_DIR"

exec "$PY" - "$METRICS_DIR" "$DAGU_API" "$@" <<'PY'
import datetime as dt
import json
import os
import re
import sys
import urllib.request

metrics_dir = sys.argv[1]
dagu_api = sys.argv[2]
args = sys.argv[3:]


def safe_name(name: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", name.strip()).strip("-")
    return cleaned or "unknown-dag"


def now_rfc3339() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(val: str):
    if not val:
        return None
    try:
        return dt.datetime.fromisoformat(val.replace("Z", "+00:00"))
    except ValueError:
        return None


def fetch_dags():
    try:
        with urllib.request.urlopen(dagu_api, timeout=2) as r:
            return json.load(r).get("dags", [])
    except Exception:
        return []


def run_duration(dag_name: str) -> float:
    for item in fetch_dags():
        if item.get("dag", {}).get("name") == dag_name:
            run = item.get("latestDAGRun") or {}
            t0 = parse_iso(run.get("startedAt", ""))
            t1 = parse_iso(run.get("finishedAt", ""))
            if t0 and t1 and t1 >= t0:
                return (t1 - t0).total_seconds()
            if t0:
                return max((dt.datetime.now(dt.timezone.utc) - t0.astimezone(dt.timezone.utc)).total_seconds(), 0.0)
    return 0.0


def write_snapshot(name: str, ok: bool, duration: float, increment: bool = True) -> None:
    path = os.path.join(metrics_dir, f"{safe_name(name)}.json")
    started_at = now_rfc3339()
    reqs = 0
    err5xx = 0
    dur_total = 0.0
    if os.path.exists(path):
        try:
            prev = json.load(open(path, "r", encoding="utf-8"))
            started_at = prev.get("started_at") or started_at
            pm = prev.get("metrics") or {}
            reqs = int(pm.get("requests_total", 0))
            err5xx = int(pm.get("responses_5xx_total", 0))
            dur_total = float(pm.get("request_duration_seconds_total", 0.0))
        except Exception:
            pass
    if increment:
        reqs += 1
        if not ok:
            err5xx += 1
        dur_total += max(duration, 0.0)
    payload = {
        "schema": "statlite-metrics/v1",
        "integration": "dagu-bash",
        "status": "UP" if ok else "DOWN",
        "started_at": started_at,
        "metrics": {
            "requests_total": reqs,
            "responses_404_total": 0,
            "responses_4xx_total": 0,
            "responses_5xx_total": err5xx,
            "request_duration_seconds_total": round(dur_total, 3),
        },
    }
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(payload, f)
        f.write("\n")
    os.replace(tmp, path)


def emit_otlp_trace(name: str, ok: bool, duration: float) -> None:
    """Best-effort OTLP HTTP trace span to local otelcol-host (:4318)."""
    otlp_url = os.environ.get("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "http://127.0.0.1:4318/v1/traces")
    end_ns = int(dt.datetime.now(dt.timezone.utc).timestamp() * 1_000_000_000)
    dur_ns = max(int(duration * 1_000_000_000), 1_000_000)
    start_ns = end_ns - dur_ns
    trace_id = os.urandom(16).hex()
    span_id = os.urandom(8).hex()
    span = {
        "resourceSpans": [
            {
                "resource": {
                    "attributes": [
                        {"key": "service.name", "value": {"stringValue": "dagu-jobs"}},
                        {"key": "host.name", "value": {"stringValue": "motog8power"}},
                        {"key": "deployment.environment", "value": {"stringValue": "homelab"}},
                    ]
                },
                "scopeSpans": [
                    {
                        "scope": {"name": "dagu.statlite-emit", "version": "1.0.0"},
                        "spans": [
                            {
                                "traceId": trace_id,
                                "spanId": span_id,
                                "name": f"dag.{safe_name(name)}",
                                "kind": 1,
                                "startTimeUnixNano": str(start_ns),
                                "endTimeUnixNano": str(end_ns),
                                "attributes": [
                                    {"key": "dagu.dag", "value": {"stringValue": name}},
                                    {"key": "dagu.outcome", "value": {"stringValue": "ok" if ok else "fail"}},
                                    {"key": "dagu.duration_s", "value": {"doubleValue": round(duration, 3)}},
                                ],
                                "status": {"code": 1 if ok else 2, "message": "" if ok else "dag failed"},
                            }
                        ],
                    }
                ],
            }
        ]
    }
    try:
        req = urllib.request.Request(
            otlp_url,
            data=json.dumps(span).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        urllib.request.urlopen(req, timeout=2).read()
    except Exception:
        pass


if args == ["--seed"]:
    for item in fetch_dags():
        name = item.get("dag", {}).get("name")
        if not name:
            continue
        path = os.path.join(metrics_dir, f"{safe_name(name)}.json")
        if os.path.exists(path):
            continue
        run = item.get("latestDAGRun") or {}
        label = str(run.get("statusLabel", "")).lower()
        ok = label not in ("failed", "error", "aborted")
        t0 = parse_iso(run.get("startedAt", ""))
        t1 = parse_iso(run.get("finishedAt", ""))
        dur = (t1 - t0).total_seconds() if (t0 and t1 and t1 >= t0) else 0.0
        write_snapshot(name, ok=ok, duration=dur, increment=bool(run))
    sys.exit(0)

if len(args) < 2:
    sys.stderr.write("usage: statlite-emit.sh <dag-name> <ok|fail> [duration_seconds]\n")
    sys.exit(2)

dag_name = args[0]
outcome = args[1].lower()
ok = outcome in ("ok", "up", "success", "0")
if len(args) >= 3:
    try:
        dur = float(args[2])
    except ValueError:
        dur = 0.0
else:
    dur = run_duration(dag_name)

write_snapshot(dag_name, ok=ok, duration=dur, increment=True)
emit_otlp_trace(dag_name, ok=ok, duration=dur)
PY

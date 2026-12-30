#!/usr/bin/env bash
# Build the minimal OpenTelemetry hostmetrics collector (otelcol-host) for the
# Moto G8 Power from the pinned opentelemetry-collector submodule.
#
# Builds OpenTelemetry Collector Builder (ocb) from
# submodules/opentelemetry-collector/cmd/builder, then cross-compiles
# openobserve/otelcol-manifest.yaml as a static linux/arm64 binary (~37 MB).
#
# Source: submodules/opentelemetry-collector (git submodule)
# Output: .build/openobserve/otelcol-host
#         .build/openobserve/OTELCOL_VERSION
#
# Requires: go.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/submodules/opentelemetry-collector"
MANIFEST="$REPO_ROOT/openobserve/otelcol-manifest.yaml"
OUT="$REPO_ROOT/.build/openobserve"

log() { printf '==> %s\n' "$*"; }

command -v go >/dev/null 2>&1 || {
	echo "go not found" >&2
	exit 1
}
[[ -f "$MANIFEST" ]] || {
	echo "missing $MANIFEST" >&2
	exit 1
}

log "updating submodule submodules/opentelemetry-collector"
git -C "$REPO_ROOT" submodule update --init submodules/opentelemetry-collector

mkdir -p "$OUT"

log "building ocb from submodules/opentelemetry-collector/cmd/builder"
(cd "$SRC/cmd/builder" && go build -o "$OUT/ocb" .)

log "cross-compiling otelcol-host (linux/arm64, static)"
(cd "$REPO_ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$OUT/ocb" --config="$MANIFEST" --ldflags="-s -w")

cp "$OUT/otelcol-src/otelcol-host" "$OUT/otelcol-host"
chmod 755 "$OUT/otelcol-host"

VERSION="v$(sed -n 's/^  version: *//p' "$MANIFEST" | head -1)"
printf '%s\n' "$VERSION" >"$OUT/OTELCOL_VERSION"

log "built: $OUT/otelcol-host ($VERSION)"

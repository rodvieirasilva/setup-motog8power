#!/usr/bin/env bash
# Build the minimal OpenTelemetry collector (otelcol-host) from the pinned
# opentelemetry-collector submodule.
#
# Includes: hostmetrics, filelog, httpcheck, otlp (127.0.0.1:4318), resource,
# memory_limiter, batch, otlphttp, health_check.
#
# Source: submodules/opentelemetry-collector (git submodule)
# Output: .build/openobserve/otelcol-host          (linux/arm64, default)
#         .build/openobserve/otelcol-host-amd64    (when TARGET=linux/amd64)
#         .build/openobserve/otelcol-host.exe      (when TARGET=windows/amd64)
#
# Usage: ./scripts/build/build-otelcol.sh [linux/arm64|linux/amd64|windows/amd64|all]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/submodules/opentelemetry-collector"
MANIFEST="$REPO_ROOT/openobserve/otelcol-manifest.yaml"
OUT="$REPO_ROOT/.build/openobserve"
TARGET="${1:-linux/arm64}"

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

if [[ ! -x "$OUT/ocb" ]]; then
	log "building ocb from submodules/opentelemetry-collector/cmd/builder"
	(cd "$SRC/cmd/builder" && go build -o "$OUT/ocb" .)
fi

build_one() {
	local goos="$1" goarch="$2" dst="$3" ext=""
	[[ "$goos" == "windows" ]] && ext=".exe"
	log "cross-compiling otelcol-host ($goos/$goarch, static)"
	(cd "$REPO_ROOT" && CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" "$OUT/ocb" --config="$MANIFEST" --ldflags="-s -w")
	cp "$OUT/otelcol-src/otelcol-host$ext" "$dst"
	[[ "$goos" != "windows" ]] && chmod 755 "$dst"
	log "built: $dst"
}

case "$TARGET" in
linux/arm64)
	build_one linux arm64 "$OUT/otelcol-host"
	;;
linux/amd64)
	build_one linux amd64 "$OUT/otelcol-host-amd64"
	;;
windows/amd64)
	build_one windows amd64 "$OUT/otelcol-host.exe"
	;;
all)
	build_one linux arm64 "$OUT/otelcol-host"
	build_one linux amd64 "$OUT/otelcol-host-amd64"
	build_one windows amd64 "$OUT/otelcol-host.exe"
	;;
*)
	echo "ERROR: unknown target '$TARGET' (expected linux/arm64, linux/amd64, windows/amd64, or all)" >&2
	exit 2
	;;
esac

VERSION="v$(sed -n 's/^  version: *//p' "$MANIFEST" | head -1)"
printf '%s\n' "$VERSION" >"$OUT/OTELCOL_VERSION"

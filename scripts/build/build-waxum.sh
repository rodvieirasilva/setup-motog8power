#!/usr/bin/env bash
# Fetch the official waxum Android build (aarch64-linux-android) for the phone.
#
# Upstream releases have no Android asset: the "Android" GitHub Actions
# workflow builds the NDK target on every push to main and uploads it as an
# artifact. This downloads the artifact of the latest successful run - the
# binary upstream CI produced - and skips the download when it is current.
#
# Output: .build/waxum-android/waxum (+ VERSION)
#
# Requires: gh, authenticated (artifacts are not public downloads).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
UPSTREAM=imtaqin/waxum
ARTIFACT=waxum-aarch64-linux-android
BUILD_DIR="${WAXUM_BUILD_DIR:-$REPO_ROOT/.build/waxum-android}"

log() { printf '==> %s\n' "$*"; }

command -v gh >/dev/null 2>&1 || {
	echo "gh is required to download the Android artifact" >&2
	exit 1
}
gh auth token >/dev/null 2>&1 || {
	echo "gh is not authenticated - run: gh auth login" >&2
	exit 1
}

read -r RUN_ID SHA <<<"$(gh run list --repo "$UPSTREAM" --workflow android.yml --branch main \
	--status success --limit 1 --json databaseId,headSha -q '.[0] | "\(.databaseId) \(.headSha)"')"
[[ -n "${RUN_ID:-}" ]] || {
	echo "no successful Android run found on $UPSTREAM main" >&2
	exit 1
}

# Prefer the release tag pointing at that commit, else main-<short sha>.
TAG="$(gh api 'repos/imtaqin/waxum/tags?per_page=100' -q '.[] | "\(.name) \(.commit.sha)"' |
	awk -v sha="$SHA" '$2 == sha { print $1 }' | head -1)"
VERSION="${TAG:-main-${SHA:0:7}}"

if [[ -x "$BUILD_DIR/waxum" && "$(cat "$BUILD_DIR/VERSION" 2>/dev/null)" == "$VERSION" ]]; then
	log "waxum up to date ($VERSION)"
	exit 0
fi

log "downloading $ARTIFACT ($VERSION, run $RUN_ID)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
gh run download "$RUN_ID" --repo "$UPSTREAM" -n "$ARTIFACT" -D "$TMP"
[[ -f "$TMP/waxum" ]] || {
	echo "artifact $ARTIFACT has no waxum binary" >&2
	exit 1
}

# Sanity check: ELF magic, then e_machine == 183 (AArch64).
if [[ "$(od -An -c -N4 "$TMP/waxum" | tr -d ' \n')" != '177ELF' ||
	"$(od -An -tu2 -j18 -N2 "$TMP/waxum" | tr -d ' ')" != 183 ]]; then
	echo "$ARTIFACT is not an Android arm64 ELF binary" >&2
	exit 1
fi

mkdir -p "$BUILD_DIR"
install -m 755 "$TMP/waxum" "$BUILD_DIR/waxum"
printf '%s\n' "$VERSION" >"$BUILD_DIR/VERSION"
log "ready: $BUILD_DIR/waxum ($VERSION)"

#!/usr/bin/env bash
# Build Vaultwarden (Bitwarden-compatible password server) for the phone.
#
# Cross-compiles for aarch64-linux-android with the Android NDK (bionic).
# The web vault is arch-independent static files: extracted from the official
# vaultwarden/web-vault image (upstream ships no binaries, only containers).
#
# Source: submodules/vaultwarden (git submodule)
# Output: .build/vaultwarden-android/aarch64-linux-android/release/vaultwarden
#         .build/vaultwarden/web-vault/
#
# Requires: rustup + cargo, Android NDK (ANDROID_NDK_HOME or
# ~/Android/Sdk/ndk/<latest>), docker or podman for the web vault.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/submodules/vaultwarden"
NDK="${ANDROID_NDK_HOME:-$(find "$HOME/Android/Sdk/ndk" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort -V | tail -1)}"
[[ -n "$NDK" && -d "$NDK" ]] || {
	echo "Android NDK not found (set ANDROID_NDK_HOME)" >&2
	exit 1
}
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
API="${ANDROID_API_LEVEL:-30}"
NDK_CC="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang"
[[ -x "$NDK_CC" ]] || {
	echo "missing $NDK_CC" >&2
	exit 1
}
TARGET=aarch64-linux-android
TARGET_DIR="${VAULTWARDEN_TARGET_DIR:-$REPO_ROOT/.build/vaultwarden-android}"
WEB_VAULT_DIR="$REPO_ROOT/.build/vaultwarden/web-vault"

log() { printf '==> %s\n' "$*"; }

if ! grep -qx "$TARGET" <<<"$(rustup target list --installed)"; then
	log "adding rust target $TARGET"
	rustup target add "$TARGET"
fi

log "updating submodule"
git -C "$REPO_ROOT" submodule update --init --recursive submodules/vaultwarden

log "building vaultwarden for $TARGET (NDK $NDK, API $API)"
cd "$SRC"
CARGO_TARGET_DIR="$TARGET_DIR" \
	CARGO_BUILD_JOBS="${VAULTWARDEN_BUILD_JOBS:-4}" \
	CC_aarch64_linux_android="$NDK_CC" \
	CXX_aarch64_linux_android="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang++" \
	AR_aarch64_linux_android="$TOOLCHAIN/bin/llvm-ar" \
	CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK_CC" \
	CMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
	ANDROID_NDK_HOME="$NDK" \
	ANDROID_ABI=arm64-v8a \
	ANDROID_PLATFORM="android-$API" \
	cargo build --release --target "$TARGET" --no-default-features --features sqlite

git -C "$REPO_ROOT/submodules/vaultwarden" describe --tags --always >"$TARGET_DIR/VERSION" 2>/dev/null || echo dev >"$TARGET_DIR/VERSION"
log "vaultwarden version: $(cat "$TARGET_DIR/VERSION")"
log "built: $TARGET_DIR/$TARGET/release/vaultwarden"

# --- web vault (static assets) ----------------------------------------------
# The upstream Dockerfile pins the web UI as vaultwarden/web-vault:<tag>.
# Keep the tag in sync with the submodule instead of hardcoding it here.
if [[ ! -f "$WEB_VAULT_DIR/index.html" ]]; then
	WEB_VAULT_TAG="$(grep -hoE 'vaultwarden/web-vault:v[0-9][0-9.]*' "$SRC"/docker/Dockerfile.* | head -n1 | cut -d: -f2)"
	[[ -n "$WEB_VAULT_TAG" ]] || {
		echo "cannot determine the web vault tag from $SRC/docker/Dockerfile.*" >&2
		exit 1
	}
	ENGINE=""
	if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
		ENGINE=docker
	elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
		ENGINE=podman
	else
		echo "docker or podman is required to extract the web vault" >&2
		exit 1
	fi
	IMAGE="docker.io/vaultwarden/web-vault:$WEB_VAULT_TAG"
	TMP="$(mktemp -d)"
	trap 'rm -rf "$TMP"' EXIT
	log "extracting web vault $WEB_VAULT_TAG from $IMAGE ($ENGINE)"
	"$ENGINE" pull --platform linux/amd64 "$IMAGE" >/dev/null
	CID="$("$ENGINE" create --platform linux/amd64 "$IMAGE")"
	"$ENGINE" export "$CID" -o "$TMP/rootfs.tar"
	"$ENGINE" rm "$CID" >/dev/null
	tar -xf "$TMP/rootfs.tar" -C "$TMP" web-vault
	mkdir -p "$WEB_VAULT_DIR"
	cp -a "$TMP/web-vault/." "$WEB_VAULT_DIR/"
	log "web vault: $WEB_VAULT_DIR"
else
	log "web vault already present: $WEB_VAULT_DIR"
fi

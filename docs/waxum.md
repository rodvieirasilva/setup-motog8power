# waxum (WhatsApp API gateway)

[waxum](https://waxum.imtaqin.id) is a REST API gateway for WhatsApp written in
Rust (Tokio): multi-session, webhook-driven, SQLite by default, with a bundled
dashboard and Swagger UI. It runs on the phone as a native Android arm64
binary.

| | |
| --- | --- |
| Source | official Android build from [imtaqin/waxum](https://github.com/imtaqin/waxum) CI (no submodule) |
| Build | `mise run waxum-build` - downloads the latest successful [`Android` workflow](https://github.com/imtaqin/waxum/actions/workflows/android.yml) artifact |
| Install | `/data/adb/waxum` on the phone (`mise run waxum-install`) |
| Listen | `0.0.0.0:3451` (`WAXUM_PORT` in `.env`) |
| Access | `http://waxum.home.arpa` via Caddy, or `http://192.168.15.188:3451` |
| Dashboard | `/` and Swagger UI at `/swagger-ui` |
| Auth | `JWT_SECRET` + `SUPERADMIN_TOKEN` from `~/.credentials` |
| Storage | SQLite `waxum.db` + `whatsapp_sessions/` under `/data/adb/waxum` |
| Boot | `/data/adb/service.d/91-waxum.sh` |

## Why not the release binary

The upstream release `waxum-*-linux-arm64` is linked against glibc, which
Android does not have (bionic). Upstream's `Android` workflow builds the
`aarch64-linux-android` target with the Android NDK on every push to `main`
(and on demand), but uploads it as a GitHub Actions artifact - release assets
only carry linux-amd64, linux-arm64 and windows-amd64.

`scripts/build/build-waxum.sh` downloads the artifact of the latest successful
run, sanity-checks it (ELF, AArch64) and skips the download when the version is
already in `.build/waxum-android`. Artifacts need an authenticated `gh`, and
GitHub expires them after a while; re-running upstream's workflow restores one.

## Build and deploy

```bash
mise run waxum-build                  # -> .build/waxum-android/waxum (+ VERSION)
mise run waxum-install                # push, configure, start, verify
```

## Update

`mise run up` (alias `u`) does everything: download the latest Android build,
redeploy, plus the other services. Manually:

```bash
mise run waxum-build && mise run waxum-install
```

## Configuration

All config is code:

- `.env` (this repo): `WAXUM_PORT`
- `~/.credentials`: `WAXUM_JWT_SECRET`, `WAXUM_SUPERADMIN_TOKEN`
- `scripts/install/install-waxum.sh` writes `/data/adb/waxum/.env` and the boot
  script from those values - do not edit the phone config by hand

Pair a WhatsApp account from the dashboard (QR / phone code) after opening
`http://waxum.home.arpa`.

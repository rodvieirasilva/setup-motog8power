# waxum (WhatsApp API gateway)

[waxum](https://waxum.imtaqin.id) is a REST API gateway for WhatsApp written in
Rust (Tokio): multi-session, webhook-driven, SQLite by default, with a bundled
dashboard and Swagger UI. It runs on the phone as a native Android arm64
binary.

| | |
| --- | --- |
| Source | official Android build from [imtaqin/waxum](https://github.com/imtaqin/waxum) CI |
| Update | on the phone: `ua` (or the Glance update button) - `scripts/phone/update-all.sh` |
| Install | `/data/adb/waxum` on the phone, config from `mise run waxum-install` |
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

So the binary is not built on the host anymore: the on-phone updater downloads
the newest artifact (authenticated - it reuses the GitHub token the Glance
installer stores) and swaps it in through process-compose. Artifacts expire
after a while; re-running upstream's workflow restores one.

## Update

On the phone (Termux) or through the Glance update button:

```bash
ua                    # update everything, waxum included
```

The updater also writes `/data/adb/waxum/VERSION` (the release tag, or
`main-<sha>` when the artifact is ahead of the last release).

## Install

`mise run waxum-install` only deploys the config: it writes
`/data/adb/waxum/.env`, installs the boot script and restarts the service
(when the binary is already there). On a fresh phone run the updater once
(`ua`) to fetch the binary.

## Configuration

All config is code:

- `.env` (this repo): `WAXUM_PORT`
- `~/.credentials`: `WAXUM_JWT_SECRET`, `WAXUM_SUPERADMIN_TOKEN`
- `scripts/install/install-waxum.sh` writes `/data/adb/waxum/.env` and the boot
  script from those values - do not edit the phone config by hand

Pair a WhatsApp account from the dashboard (QR / phone code) after opening
`http://waxum.home.arpa`.

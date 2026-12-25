# Tailscale

Private mesh VPN so the phone is reachable from anywhere without opening any
router port. Free tier, no domain needed.

| | |
| --- | --- |
| Runs on | the phone, root daemon from `/data/adb/tailscale` |
| Binary | static arm64 build from `pkgs.tailscale.com` |
| Node name | `motog8power` |
| Tailnet | `bicolor-goanna.ts.net` (MagicDNS + HTTPS certs enabled) |
| State | `/data/adb/tailscale/tailscaled.state` |
| Socket | `/data/adb/tailscale/tailscaled.sock` |
| Boot | `/data/adb/service.d/90-tailscale.sh` |
| Setup | `mise run tailscale` (`scripts/install/install-tailscale.sh`) |

## Android routing fix

Android keeps the default route in a per-network table (`wlan0`) instead of
`main`. Tailscale adds policy rules at priorities `5210`–`5250` for its own
marked underlay sockets (`fwmark 0x80000/0xff0000` → `main` → `default` →
`unreachable`) and `5270` for Tailscale peer traffic (`lookup 52`), while
Android's own default fallback at `22000` only matches `iif lo`.

Without extra rules, `tailscaled` fails with `connect: network is unreachable`
at `5250`, and forwarded subnet-router packets from `tailscale0` hit `32000:
unreachable`. Putting an unconditional `lookup wlan0` before `5270` would
shadow `table 52` and break all IPv4 Tailscale traffic, so two targeted rules
are used instead:

```sh
ip rule add pref 5240 from all fwmark 0x80000/0xff0000 lookup wlan0
ip rule add pref 5280 iif tailscale0 lookup wlan0
```

- `5240` routes `tailscaled`'s marked underlay traffic via `wlan0` right before
  `5250: unreachable`, leaving `5270: lookup 52` intact.
- `5280` routes packets forwarded from `tailscale0` (subnet router) via `wlan0`
  after `5270: lookup 52`.

The `tailscaled` entry in `process-compose/process-compose.yaml` (and the
fallback boot script in `scripts/install/install-tailscale.sh`) ensures both
rules on start (idempotent). Remove them with `ip rule del pref 5240` and
`ip rule del pref 5280` if you ever need to.

## Login

Two ways:

- **Auth key**: `TAILSCALE_AUTH_KEY` in `~/.credentials`, used by
  `mise run tailscale`. Generate a *reusable* key in the admin console -
  single-use keys stop working after the first attempt.
- **Interactive**: run `tailscale up` (no key) and open the printed
  `https://login.tailscale.com/a/...` URL. This is how the phone was first
  registered.

## Access from another machine

Install Tailscale on that machine and log in to the same tailnet, e.g. on
Omarchy:

```sh
sudo pacman -S tailscale
sudo systemctl enable --now tailscaled
sudo tailscale up
```

Then every port of the phone is reachable on its tailnet name/IP - SSH
(`22`/`8022`), Caddy (`80`/`443`), AdGuard (`53`/`3000`), waxum (`3451`):

```sh
ssh root@motog8power
curl http://motog8power/
```

Notes:

- `--accept-dns=false` is set so Tailscale never touches the phone's own DNS
  (AdGuard Home stays authoritative).
- SELinux prints a health warning for Tailscale SSH; the regular sshd still
  works fine over the tailnet address.

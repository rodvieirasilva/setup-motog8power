#!/system/bin/sh
# Fetch/renew the Tailscale-issued TLS certificate used by Caddy for the
# vault's MagicDNS name (https://motog8power.bicolor-goanna.ts.net) and
# restart Caddy when it changed.
#
# Tailscale issues a publicly trusted Let's Encrypt certificate through its
# DNS-01 integration; --min-validity only reissues when less than 30 days are
# left. Run daily by Dagu (dagu/dags/tailscale-cert.yaml).

NAME=motog8power.bicolor-goanna.ts.net
CERT_DIR=/data/adb/caddy/certs
TS=/data/adb/tailscale/tailscale
SOCK=/data/adb/tailscale/tailscaled.sock

mkdir -p "$CERT_DIR"
cp -f "$CERT_DIR/$NAME.crt" "$CERT_DIR/$NAME.crt.prev" 2>/dev/null || true

"$TS" --socket="$SOCK" cert \
	--cert-file "$CERT_DIR/$NAME.crt" \
	--key-file "$CERT_DIR/$NAME.key" \
	--min-validity=720h "$NAME" || exit 1

if ! cmp -s "$CERT_DIR/$NAME.crt" "$CERT_DIR/$NAME.crt.prev"; then
	echo "certificate changed - restarting Caddy"
	/data/adb/process-compose/process-compose process restart caddy -p 9001
fi
rm -f "$CERT_DIR/$NAME.crt.prev"

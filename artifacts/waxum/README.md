waxum prebuilt for the phone
============================

The patched aarch64-linux-android build from the rodvieirasilva/waxum fork
CI (the "Android" GitHub Actions workflow, uploaded as the
waxum-aarch64-linux-android artifact). It adds the bridge env filters
(`BRIDGE_INCLUDE_OWN_MESSAGES`, `BRIDGE_OWN_PREFIXES`, ...), which upstream
v0.19.0 lacks. The phone cannot build it, and upstream releases have no
Android asset.

Version: main-af26d3e (run 51446276291, fork branch feat/bridge-forwarding-rules)

Updates run on the phone: `ua` (scripts/phone/update-all.sh) downloads the
newest artifact and swaps the binary through process-compose.

Restore:

  adb push waxum /data/local/tmp/waxum
  adb shell su -c 'cp /data/local/tmp/waxum /data/adb/waxum/waxum
    chmod 755 /data/adb/waxum/waxum; rm /data/local/tmp/waxum'

Or restart it through process-compose after the copy:
  adb shell su -c '/data/adb/process-compose/process-compose process restart waxum -p 9001'

sha256:
  fc458fbad968a97e16ed46ee7f5db8d246a5cfc041f52e142e942420388f102d  waxum

waxum prebuilt for the phone
============================

The official aarch64-linux-android build from imtaqin/waxum CI (the
"Android" GitHub Actions workflow, uploaded as the
waxum-aarch64-linux-android artifact). The phone cannot build it, and
upstream releases have no Android asset.

Version: v0.19.0 (run 50799889383, commit 4cd5720)

Updates run on the phone: `ua` (scripts/phone/update-all.sh) downloads the
newest artifact and swaps the binary through process-compose.

Restore:

  adb push waxum /data/local/tmp/waxum
  adb shell su -c 'cp /data/local/tmp/waxum /data/adb/waxum/waxum
    chmod 755 /data/adb/waxum/waxum; rm /data/local/tmp/waxum'

Or restart it through process-compose after the copy:
  adb shell su -c '/data/adb/process-compose/process-compose process restart waxum -p 9001'

sha256:
  99ab96493027c92c7b99e4b2f8e27b03da64136a4b623393534df3f96e38d440  waxum

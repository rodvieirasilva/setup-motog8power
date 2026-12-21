vaultwarden prebuilt for the phone
=================================

Cross-built on the computer for aarch64-linux-android by
scripts/build/build-vaultwarden.sh (Rust + the Android NDK toolchain), from
submodules/vaultwarden. The phone cannot build it.

The web vault is not stored here (186 MB of static files): the build script
extracts it from the official vaultwarden/web-vault image into
.build/vaultwarden/web-vault, and install-vaultwarden.sh deploys it.

Version: 1.38.0-1-gd0eb0002 (submodule d0eb00028)

Restore (the installer also deploys it):

  adb push vaultwarden /data/local/tmp/vaultwarden
  adb shell su -c 'cp /data/local/tmp/vaultwarden /data/adb/vaultwarden/vaultwarden
    chmod 755 /data/adb/vaultwarden/vaultwarden; rm /data/local/tmp/vaultwarden'

Or restart it through process-compose after the copy:
  adb shell su -c '/data/adb/process-compose/process-compose process restart vaultwarden -p 9001'

sha256:
  2689bb960d9d8e92e40d443b65e55d41060dc9659489aac24c9997e009047a68  vaultwarden

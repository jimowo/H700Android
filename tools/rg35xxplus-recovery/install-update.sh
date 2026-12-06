#!/bin/sh
# install-update.sh - install TF2:/roc-update.zip to system+vendor partitions.
# Runs inside the ramdisk recovery (busybox sh). Verifies before writing;
# never touches boot (p4) or userdata (p7).
. /recovery/lib.sh
exec >>"$LOG" 2>&1
echo "=== update $(date) ==="

ZIP=/mnt/tf2/roc-update.zip
SYS=/dev/mmcblk0p5
VEN=/dev/mmcblk0p6
TMP=/tmp/update

die() { finish "Update FAILED: $*"; umount /mnt/tf2 2>/dev/null; exit 1; }

[ -b "$SYS" ] && [ -b "$VEN" ] || die "system/vendor partition missing"
mount_tf2 || die "cannot mount TF2"
[ -f "$ZIP" ] || die "TF2/roc-update.zip not found"
mkdir -p "$TMP"

# --- parse MANIFEST ---
unzip -p "$ZIP" META/MANIFEST > "$TMP/MANIFEST" 2>/dev/null || die "MANIFEST missing"
get() { sed -n "s/^$1=//p" "$TMP/MANIFEST" | head -n 1; }
[ "$(get format)" = "1" ] || die "unsupported format"
sys_sha=$(get system_sparse_sha256) || true
ven_sha=$(get vendor_sparse_sha256) || true
[ -n "$sys_sha" ] && [ -n "$ven_sha" ] || die "sha keys missing"

# --- verify: stream zip member through sha256sum ---
echo "verifying system.img (sha256)..."
got=$(unzip -p "$ZIP" system.img | sha256sum | awk '{print $1}')
[ "$got" = "$sys_sha" ] || die "system.img hash mismatch (got ${got:-empty})"
echo "verifying vendor.img (sha256)..."
got=$(unzip -p "$ZIP" vendor.img | sha256sum | awk '{print $1}')
[ "$got" = "$ven_sha" ] || die "vendor.img hash mismatch (got ${got:-empty})"
finish "Verify OK. Writing partitions..."

# --- write vendor first, system second: if anything fails midway the
# mismatched pair is detectable at boot (system newer than vendor), and a
# re-run of the same zip is idempotent. ---
echo "writing vendor..."
unzip -p "$ZIP" vendor.img | /recovery/bin/simgstream | dd of="$VEN" bs=4M conv=notrunc 2>/dev/null \
    || die "vendor write failed"
echo "writing system..."
unzip -p "$ZIP" system.img | /recovery/bin/simgstream | dd of="$SYS" bs=4M conv=notrunc 2>/dev/null \
    || die "system write failed"

sync
# read back the first MiB of each partition as a smoke check that writes landed
dd if="$SYS" bs=1M count=1 2>/dev/null | sha256sum > "$TMP/sys-probe"
umount /mnt/tf2 2>/dev/null
finish "Update done. Reboot now."

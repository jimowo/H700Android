#!/bin/sh
# Run only from the recovery update menu with TF1 identified by the first stage.
set -o pipefail || exit 1
. /recovery/lib.sh
exec >>"$LOG" 2>&1
die() { finish "Update failed: $*"; exit 1; }
mount_tf2 || die "Cannot mount TF2"
trap 'umount /mnt/tf2 2>/dev/null || :' EXIT
ZIP=/mnt/tf2/roc-update.zip
[ -f "$ZIP" ] || die "Place roc-update.zip in the root of TF2"
case "$ROC_TF1" in /dev/mmcblk0|/dev/mmcblk1) ;; *) die "Missing TF1 identity";; esac
mkdir -p /tmp/update || die "Cannot create temporary directory"
manifest=/tmp/update/MANIFEST
unzip -p "$ZIP" META/MANIFEST > "$manifest" || die "Cannot read manifest"
get() { sed -n "s/^$1=//p" "$manifest"; }
[ "$(get format)" = 1 ] && [ "$(get family)" = roc004-user-patch5 ] || die "Incompatible package"
for name in system vendor; do
    if [ "$name" = system ]; then n=5; bytes=8589934592; else n=6; bytes=2147483648; fi
    part="${ROC_TF1}p$n"
    [ -b "$part" ] || die "Missing $name"
    sys="/sys/class/block/${part##*/}"
    grep -qx "PARTNAME=$name" "$sys/uevent" || die "Incorrect $name partition"
    [ "$(cat "$sys/size")" = "$((bytes / 512))" ] && [ "$(get "${name}_raw_bytes")" = "$bytes" ] || die "Unexpected $name size"
    devno=$(cat "$sys/dev") || die "Cannot identify $name"
    awk -v dev="$devno" '$3==dev {found=1} END {exit found ? 1 : 0}' /proc/self/mountinfo || die "$name is mounted"
    hash=$(unzip -p "$ZIP" "$name.img" | sha256sum) || die "$name sparse read failed"
    [ "${hash%% *}" = "$(get "${name}_sparse_sha256")" ] || die "$name sparse digest mismatch"
    # This BusyBox wc wraps on large streams. dd reblocks short pipe
    # reads into MiB records; a trailing partial record must also fail.
    report=/tmp/update/length-"$name"
    unzip -p "$ZIP" "$name.img" | /recovery/bin/simgstream | dd ibs=64k obs=1M of=/dev/null 2>"$report" || die "$name length check failed"
    expected="$((bytes / 1048576))+0 records out"
    grep -Fqx "$expected" "$report" || { cat "$report"; die "$name expanded size mismatch"; }
    hash=$(unzip -p "$ZIP" "$name.img" | /recovery/bin/simgstream | sha256sum) || die "$name expansion failed"
    [ "${hash%% *}" = "$(get "${name}_raw_sha256")" ] || die "$name expanded digest mismatch"
done
for name in vendor system; do
    if [ "$name" = system ]; then n=5; else n=6; fi
    part="${ROC_TF1}p$n"
    unzip -p "$ZIP" "$name.img" | /recovery/bin/simgstream | dd of="$part" bs=4M conv=notrunc || die "$name write failed"
    sync
    hash=$(sha256sum "$part") || die "$name readback failed"
    [ "${hash%% *}" = "$(get "${name}_raw_sha256")" ] || die "$name readback mismatch"
done
finish "Update verified. Reboot to Android."

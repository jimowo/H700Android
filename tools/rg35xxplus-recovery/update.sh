#!/bin/sh
# update.sh - Install TF2:/roc-update.zip (system+vendor only), falling back
# to the original full-card restore when no update zip is present. The UI
# button (binary-patched label "Install update") invokes this script.
. /recovery/lib.sh
exec >>"$LOG" 2>&1
echo "=== update-or-restore $(date) ==="

mount_tf2 || exit 1
if [ -f /mnt/tf2/roc-update.zip ]; then
    echo "roc-update.zip found; running incremental update"
    # install logic inlined: verify both sparse images, then write p6 then p5
    ZIP=/mnt/tf2/roc-update.zip
    SYS=$(syspart 5) || { finish "no system partition"; exit 1; }
    VEN=$(syspart 6) || { finish "no vendor partition"; exit 1; }
    TMP=/tmp/update
    mkdir -p "$TMP"
    unzip -p "$ZIP" META/MANIFEST > "$TMP/MANIFEST" 2>/dev/null || { finish "MANIFEST missing"; exit 1; }
    get() { sed -n "s/^$1=//p" "$TMP/MANIFEST" | head -n 1; }
    [ "$(get format)" = "1" ] || { finish "unsupported format"; exit 1; }
    sys_sha=$(get system_sparse_sha256); ven_sha=$(get vendor_sparse_sha256)
    [ -n "$sys_sha" ] && [ -n "$ven_sha" ] || { finish "sha keys missing"; exit 1; }
    got=$(unzip -p "$ZIP" system.img | sha256sum | awk '{print $1}')
    [ "$got" = "$sys_sha" ] || { finish "system hash mismatch"; exit 1; }
    got=$(unzip -p "$ZIP" vendor.img | sha256sum | awk '{print $1}')
    [ "$got" = "$ven_sha" ] || { finish "vendor hash mismatch"; exit 1; }
    finish "Verify OK. Writing..."
    unzip -p "$ZIP" vendor.img | /recovery/bin/simgstream | dd of="$VEN" bs=4M conv=notrunc 2>/dev/null || { finish "vendor write failed"; exit 1; }
    unzip -p "$ZIP" system.img | /recovery/bin/simgstream | dd of="$SYS" bs=4M conv=notrunc 2>/dev/null || { finish "system write failed"; exit 1; }
    sync
    umount /mnt/tf2 2>/dev/null
    finish "Update done. Reboot now."
else
    echo "no roc-update.zip; falling back to full-card restore"
    f=/mnt/tf2/restore.img.gz
    [ -f "$f" ] || { finish "Put TF2/roc-update.zip or TF2/restore.img.gz first"; umount /mnt/tf2; exit 1; }
    TF1=$(tf1_dev) || { finish "TF1 not found"; exit 1; }
    echo "Restoring $f -> $TF1"
    if gunzip -c "$f" | dd of="$TF1" bs=4M conv=notrunc 2>/dev/null; then
        sync; umount /mnt/tf2; finish "Restore done. Reboot now."
    else
        finish "Restore FAILED"; exit 1
    fi
fi

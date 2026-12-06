#!/bin/bash
# Verify out2/boot-recovery.img against the device's real boot partition.
set -e
B=/tmp/rec-build
rm -rf "$B/verify2" && mkdir -p "$B/verify2"
python3 /tmp/unpack_boot.py "$B/out2/boot-recovery.img" "$B/verify2" > "$B/verify2/params.txt"
echo "=== 1. header (vs device) ==="
diff <(sed "s#/tmp/devboot#X#g" /tmp/devboot/../devboot/params.json 2>/dev/null; python3 /tmp/unpack_boot.py /tmp/dev-boot.bin /tmp/rec-build/verify2.tmp | sed 's#/tmp/rec-build/verify2.tmp#X#g') <(sed "s#$B/verify2#X#g" "$B/verify2/params.txt") || true
rm -rf "$B/verify2.tmp"
echo "=== 2. kernel ==="; cmp /tmp/devboot/kernel "$B/verify2/kernel" && echo "kernel: IDENTICAL"
echo "=== 3. dtb ==="; cmp /tmp/devboot/dtb "$B/verify2/dtb" && echo "dtb: IDENTICAL"
echo "=== 4. ramdisk round-trip ==="
rm -rf "$B/verify2/rd" && mkdir -p "$B/verify2/rd"
(cd "$B/verify2/rd" && gunzip -c ../ramdisk.gz | cpio -idm --quiet 2>/dev/null)
echo "file count: $(find "$B/verify2/rd" -type f | wc -l) (expect 191)"
(cd "$B/verify2/rd" && find . -type f | sort | xargs sha256sum | awk '{print $1"  "$2}' | sort -k2) > "$B/verify2/rd.sha"
(cd "$B/rd" && find . -type f | sort | xargs sha256sum | awk '{print $1"  "$2}' | sort -k2) > "$B/rd.sha"
cmp "$B/verify2/rd.sha" "$B/rd.sha" && echo "round-trip: IDENTICAL to assembled tree"
echo "=== 5. partition fit ==="; echo "$(stat -c %s "$B/out2/boot-recovery.img") / 67108864 bytes"
sha256sum "$B/out2/boot-recovery.img"

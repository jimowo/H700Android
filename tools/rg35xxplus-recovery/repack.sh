#!/bin/bash
# Repack a recovery boot image on top of the device's real 0.0.4 boot partition.
set -e
B=/tmp/rec-build
rm -rf "$B/out2" && mkdir -p "$B/out2"
rm -rf "$B/rd-pack" && cp -a "$B/rd" "$B/rd-pack"
(cd "$B/rd-pack" && fakeroot sh -c 'find . | cpio -o -H newc --quiet | gzip -9') > "$B/out2/ramdisk.gz"
rm -rf "$B/rd-pack"
python3 /work/android/system/core/mkbootimg/mkbootimg.py \
  --header_version 2 --kernel /tmp/devboot/kernel --ramdisk "$B/out2/ramdisk.gz" --dtb /tmp/devboot/dtb \
  --pagesize 0x00000800 --base 0x00000000 \
  --kernel_offset 0x40080000 --ramdisk_offset 0x42000000 --second_offset 0x40f00000 \
  --tags_offset 0x40000100 --dtb_offset 0x0000000044000000 \
  --board sun50i_arm64 --os_version 0 --os_patch_level 0 \
  --cmdline 'selinux=1 enforcing=1 androidboot.selinux=enforcing' \
  -o "$B/out2/boot-recovery.img"
ls -la "$B/out2/"

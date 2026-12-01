#!/bin/bash
# TF 卡写读一致性快测（1GB pattern）
echo "=== 生成测试块 ==="
dd if=/dev/urandom of=/tmp/pattern.bin bs=1m count=1024 2>/dev/null
A=$(shasum -a 256 /tmp/pattern.bin | cut -c1-24)
echo "写入哈希 A: $A"
diskutil unmountDisk /dev/disk5 2>/dev/null
echo "=== 写入卡 ==="
sudo dd if=/tmp/pattern.bin of=/dev/rdisk5 bs=4m 2>&1 | tail -1
sync
echo "=== 读回 ==="
B=$(sudo dd if=/dev/rdisk5 bs=1m count=1024 2>/dev/null | shasum -a 256 | cut -c1-24)
echo "读回哈希 B: $B"
if [ "$A" = "$B" ]; then echo "✅ 卡前 1GB 写读一致"; else echo "❌ 卡写读不一致 —— 卡（或读卡器）硬件故障实锤"; fi

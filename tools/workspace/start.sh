#!/bin/bash
# 构建容器复活脚本（Mac 重启后执行一次）
docker start roc-build
docker exec roc-build bash -c "
  mountpoint -q /work || mount -o loop /more/roc-build/roc-build.ext4.img /work
  swapon /work/swapfile 2>/dev/null
  df -h /work | tail -1
"
echo "容器 roc-build 已就绪"

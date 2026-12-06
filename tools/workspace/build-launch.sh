#!/bin/bash
# ROC OS 构建发射器 v2：清锁 + 正统 run-limited.sh 路径
docker exec roc-build bash -c 'pkill -9 -f "tools/public_build/build.sh" 2>/dev/null; sleep 1; rm -f /tmp/h700-android10-low-pressure.lock'
exec docker exec roc-build bash -c '
  cd /work/H700Android
  export ROC_J=${ROC_J:--j8}
  export ROC_CCACHE=1
  export CCACHE_DIR=/work/ccache
  exec nice -n 19 taskset -c 0-7 bash tools/public_build/run-limited.sh --inside bash tools/public_build/build.sh /work/android /work/android-out
'

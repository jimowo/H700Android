#!/bin/bash
# release_rg35xxplus.sh - one-click community release pipeline (RG35XX Plus).
#
# Runs on the Mac host and drives the roc-build container. Phases:
#   doctor  - preflight: container/disk/mounts/inputs/manifest drift/binding
#   build   - incremental systemimage (container)
#   receipt - record_build (receipt bound to current manifest)
#   pack    - content gate + assemble + 004 boot chain + recovery boot inject
#   zip     - TF2 update package (MANIFEST + sparse system/vendor)
#   collect - pull artifacts to the workspace + write sha256 files
#   upload  - gh release upload --clobber  (ONLY with --upload)
#
# Resumable: skip any phase with --skip-build / --skip-pack / --skip-zip.
# Every phase logs to OUT_DIR/logs/<phase>.log in the container.
#
# Usage:
#   release_rg35xxplus.sh [--upload] [--skip-build] [--fresh-image]
#       [--boot-img PATH] [--out-dir PATH] [--tag TAG] [--repo REPO]
set -euo pipefail

CONTAINER=${CONTAINER:-roc-build}
TAG=${TAG:-v0.0.4-patch3}
GH_REPO=${GH_REPO:-leisurehuang/H700Android}
# Mac-side repo (git source of truth) and workspace output dir
MAC_REPO=${MAC_REPO:-"$HOME/Documents/35xx-plus/H700Android"}
OUT_DIR=${OUT_DIR:-/Volumes/MORE/roc-build/patch3-fix}
# Container-side constants of this workspace
C_REPO=/work/H700Android
C_ANDROID=/work/android
C_PRODUCT=/work/android-out/target/product/roc_os_source64
C_INPUTS=/work/image-inputs
C_GZ004=/more/roc-build/ROC_OS_ARM64_ver0.0.4.img.gz
C_BOOTFIXED=/work/boot-fixed.img
C_LOGS=/work/release-logs
# VPU ABI fix: three upstream "_64" prebuilt libs are actually 32-bit ELF.
# Correct copies + idempotent apply.sh live on the external disk (not Git).
C_ABI_FIX=/more/roc-build/binary-fixes/20261201-cedarx-abi
C_ABI_EXPECT='a6c8a24162e083966a3597b84354667afd604af8a910f23f0f076b3cea992cdf  libawh265soft.so
197ddc262a81d6bf64aeb42c998ebff32a90319fa916b1e4131002aae5308a68  libawvp9soft.so
8bc0ad4d1344ddd1afc6e1369576c60d16beb5c99f50f286f47e51331f642c46  libawwmv12soft.so'
# WebView: upstream prebuilt is Chromium 74 (2019); apps now require 101+.
# Cromite SystemWebView 153 keeps the package name, so the build re-signs it
# with the ROM releasekey and no framework config changes are needed.
C_WV_FIX=/more/roc-build/binary-fixes/20261203-webview153
C_WV_SHA=dcb233a86d58ca922f8aa08dd4216c9158450866286d727a1358e502e935baa3

UPLOAD=0; SKIP_BUILD=0; FRESH_IMAGE=0; DOCTOR_ONLY=0
while [ $# -gt 0 ]; do case "$1" in
    --upload) UPLOAD=1;;
    --skip-build) SKIP_BUILD=1;;
    --fresh-image) FRESH_IMAGE=1;;
    --doctor) DOCTOR_ONLY=1;;
    --boot-img) C_BOOTFIXED=$2; shift;;
    --out-dir) OUT_DIR=$2; shift;;
    --tag) TAG=$2; shift;;
    --repo) GH_REPO=$2; shift;;
    *) echo "unknown arg: $1" >&2; exit 2;;
esac; shift; done

C_OUT=/work/$(basename "$OUT_DIR")-pack   # container-side pack output (derived; must be set after --out-dir parsing)

say() { printf '\n=== %s\n' "$*"; }
die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

DEXEC() { docker exec "$CONTAINER" bash -c "$1"; }

# ---------- doctor ----------
say "doctor: preflight"
DEXEC "test -d $C_ANDROID && test -d $C_PRODUCT" \
  || die "container $CONTAINER not up or /work not loop-mounted (run start.sh)"
DEXEC "mountpoint -q /work" || die "/work is not a mountpoint in container"

DEXEC "rm -f /work/android-out/.lock"
# reclaim disk: expandable intermediates from previous pack runs (the .gz
# artifact and result.json are kept - they are the collected deliverables).
# Intermediates are sparse on the loop ext4, so this frees a few GiB only;
# the hard requirement is checked below.
DEXEC "rm -f $C_OUT/ROC_OS_ARM64_community.img $C_OUT/*.raw"
if DEXEC "pgrep -f '[s]oong_ui|[c]kati' >/dev/null"; then
  die "stale soong/kati processes still running in container"
fi
AVAIL_MB=$(DEXEC "df -BM --output=avail /work | tail -1 | tr -dc '0-9'")
if [ "${AVAIL_MB:-0}" -lt 10000 ]; then
  die "/work free space ${AVAIL_MB}MB < 10000MB - clean old pack-out-* dirs"
fi
[ "$AVAIL_MB" -lt 25000 ] && echo "NOTE: /work free ${AVAIL_MB}MB - pack needs ~15GB real (sparse)"
DEXEC "test -f $C_GZ004" || die "missing 0.0.4 official image: $C_GZ004"
DEXEC "test -f $C_INPUTS/prefix.raw && test -f $C_INPUTS/backup_gpt.raw" \
  || die "missing pack inputs in $C_INPUTS"
DEXEC "test -f $C_BOOTFIXED" || die "missing boot image: $C_BOOTFIXED (boot-fixed injection)"
DEXEC "test -e $C_ANDROID/device/roc/roc_os_release_candidate/.private-signing" \
  || die "missing private signing symlink"
# VPU ABI fix inputs must be present and byte-exact before the build phase.
DEXEC "test -x $C_ABI_FIX/apply.sh" \
  || die "missing VPU ABI fix apply.sh: $C_ABI_FIX"
if ! DEXEC "cd $C_ABI_FIX && printf '%s\n' '$C_ABI_EXPECT' | sha256sum -c --status"; then
  die "VPU ABI fix binaries hash mismatch in $C_ABI_FIX"
fi
DEXEC "test -x $C_WV_FIX/apply.sh" \
  || die "missing WebView upgrade apply.sh: $C_WV_FIX"
if ! DEXEC "cd $C_WV_FIX && printf '%s  %s\n' '$C_WV_SHA' webview.apk | sha256sum -c --status"; then
  die "WebView upgrade apk hash mismatch in $C_WV_FIX"
fi

# manifest drift + binding (single source of truth for source identity)
DEXEC "python3 $C_REPO/tools/public_build/manifest_tool.py check --manifest $C_REPO/build-support/public/source-manifest.json --tree $C_ANDROID" \
  || die "source tree drifted from manifest - reconcile before releasing"
DEXEC "python3 - <<'PY'
import hashlib, json
sha = lambda p: hashlib.sha256(open(p,'rb').read()).hexdigest()
mf = sha('$C_REPO/build-support/public/source-manifest.json')
prep = json.load(open('$C_ANDROID/.roc-public/prepare.json'))
if prep.get('source_manifest_sha256') != mf:
    prep['source_manifest_sha256'] = mf
    json.dump(prep, open('$C_ANDROID/.roc-public/prepare.json','w'), indent=2)
    print('prepare.json binding resynced to manifest', mf[:16])
else:
    print('manifest binding consistent', mf[:16])
PY"

if [ "$UPLOAD" = 1 ]; then gh auth status >/dev/null 2>&1 || die "gh not authenticated"; fi
mkdir -p "$OUT_DIR/logs"
echo "doctor OK"
[ "$DOCTOR_ONLY" = 1 ] && exit 0

# ---------- build ----------
if [ "$SKIP_BUILD" = 1 ]; then
  say "build: SKIPPED"
else
  say "build: vendor ABI fix (CedarX HEVC/VP9)"
  DEXEC "$C_ABI_FIX/apply.sh > $C_LOGS-abi-fix.log 2>&1" \
    || die "VPU ABI fix apply failed - see container $C_LOGS-abi-fix.log"
  DEXEC "cd $C_ANDROID && export OUT_DIR=/work/android-out ROC_RELEASE_KEYS_DIR=/work/keys \
    LD_LIBRARY_PATH=/work/android-out/host-compat/lib:/work/android-out/host-compat/lib32:/work/android-out/host-compat/lib64 && \
    source build/envsetup.sh >/dev/null 2>&1 && lunch roc_os_release_candidate-eng >/dev/null 2>&1 && \
    m libawh265soft.vendor libawvp9soft.vendor libawwmv12soft.vendor -j8 \
      >> $C_LOGS-abi-fix.log 2>&1; echo EXIT=\$? >> $C_LOGS-abi-fix.log; tail -3 $C_LOGS-abi-fix.log" \
    && DEXEC "grep -q 'EXIT=0' $C_LOGS-abi-fix.log" \
    || die "vendor ABI module rebuild failed - see container $C_LOGS-abi-fix.log"
  DEXEC "file -b $C_PRODUCT/vendor/lib64/libawh265soft.so | grep -q '^ELF 64-bit LSB'" \
    || die "ABI fix did not produce 64-bit vendor library"
  echo "vendor ABI fix OK"

  say "build: WebView 153 prebuilt"
  DEXEC "$C_WV_FIX/apply.sh > $C_LOGS-webview-fix.log 2>&1" \
    || die "WebView upgrade apply failed - see container $C_LOGS-webview-fix.log"
  DEXEC "cat $C_LOGS-webview-fix.log"
  echo "WebView prebuilt OK"

  say "build: incremental systemimage"
  [ "$FRESH_IMAGE" = 1 ] && DEXEC "rm -rf $C_PRODUCT/obj/PACKAGING/systemimage_intermediates $C_PRODUCT/system.img"
  DEXEC "cd $C_ANDROID && export OUT_DIR=/work/android-out ROC_RELEASE_KEYS_DIR=/work/keys \
    LD_LIBRARY_PATH=/work/android-out/host-compat/lib:/work/android-out/host-compat/lib32:/work/android-out/host-compat/lib64 && \
    source build/envsetup.sh >/dev/null 2>&1 && lunch roc_os_release_candidate-eng >/dev/null 2>&1 && \
    make systemimage vendorimage -j8 > $C_LOGS-build.log 2>&1; echo EXIT=\$? >> $C_LOGS-build.log; tail -3 $C_LOGS-build.log" \
    && DEXEC "grep -q 'EXIT=0' $C_LOGS-build.log" \
    || die "build failed - see container $C_LOGS-build.log"
  DEXEC "test -f $C_PRODUCT/system.img" || die "system.img not produced"
  DEXEC "test $C_PRODUCT/vendor.img -nt $C_ABI_FIX/libawh265soft.so" \
    || die "vendor.img not rebuilt after ABI fix - vendorimage phase missing"
  WV_BUILT=$C_PRODUCT/system/product/app/webview/webview.apk
  DEXEC "test -f $WV_BUILT && test \$(stat -c %s $WV_BUILT) -gt 250000000" \
    || die "built webview.apk is not the Cromite 153 prebuilt (stale or undersized)"
  echo "build OK"
fi

# ---------- receipt ----------
say "receipt: record_build"
DEXEC "cd $C_REPO && python3 tools/public_build/record_build.py --source $C_ANDROID --product $C_PRODUCT" \
  || die "receipt failed (manifest/tree/images mismatch)"
echo "receipt OK"

# ---------- pack ----------
say "pack: content gate + assemble + boot injection"
DEXEC "rm -rf $C_OUT && cd $C_REPO/tools/public_build && \
  ROC_ALLOW_ENG=1 ROC_USE_004_BOOT=1 ROC_004_GZ=$C_GZ004 ROC_BOOT_IMG=$C_BOOTFIXED \
  python3 pack.py --inputs $C_INPUTS --product $C_PRODUCT --output $C_OUT" \
  || die "pack failed - gate or assembly error, see pack output above"
DEXEC "test -f $C_OUT/ROC_OS_ARM64_community.img.gz" || die "packed gz missing"
echo "pack OK"

# ---------- zip ----------
say "zip: TF2 update package"
DEXEC "cd /tmp && rm -rf relzip && mkdir -p relzip/META && \
  cp $C_PRODUCT/system.img relzip/system.img && cp $C_PRODUCT/vendor.img relzip/vendor.img && \
  SYS_SHA=\$(sha256sum relzip/system.img | awk '{print \$1}') && \
  VEN_SHA=\$(sha256sum relzip/vendor.img | awk '{print \$1}') && \
  printf 'format=1\nname=ROC OS community patch\nbuild_id=eng.root.%s\nsystem_sparse_sha256=%s\nvendor_sparse_sha256=%s\nsystem_raw_bytes=8589934592\nvendor_raw_bytes=2147483648\n' \"\$(date +%Y%m%d)\" \"\$SYS_SHA\" \"\$VEN_SHA\" > relzip/META/MANIFEST && \
  cat relzip/META/MANIFEST && \
  (cd relzip && zip -q -r -9 /work/roc-update.zip META system.img vendor.img) && \
  rm -rf /tmp/relzip && sha256sum /work/roc-update.zip" \
  || die "update zip failed"
echo "zip OK"

# ---------- collect ----------
say "collect: pull artifacts + sha256"
GZ_NAME="ROC_OS_ARM64_community.img.gz"
DEXEC "sha256sum $C_OUT/$GZ_NAME /work/roc-update.zip $C_BOOTFIXED" > "$OUT_DIR/raw-hashes.txt"
docker exec "$CONTAINER" cat "$C_OUT/$GZ_NAME" > "$OUT_DIR/$GZ_NAME"
docker exec "$CONTAINER" cat /work/roc-update.zip > "$OUT_DIR/roc-update.zip"
cp "$OUT_DIR/raw-hashes.txt" "$OUT_DIR/sha256-$(date +%Y%m%d).txt"
# verify pulled bytes match container-side hashes
( cd "$OUT_DIR" && sha256sum -c <( awk '$2 !~ /boot-fixed/ {print $1"  "$2}' raw-hashes.txt | sed "s#  .*/#  #" ) >/dev/null 2>&1 ) \
  || { ( cd "$OUT_DIR" && sha256sum "$GZ_NAME" roc-update.zip ); die "pulled artifact hash mismatch"; }
echo "collect OK -> $OUT_DIR"

# ---------- summary ----------
say "summary"
cat "$OUT_DIR/raw-hashes.txt"
ls -la "$OUT_DIR/$GZ_NAME" "$OUT_DIR/roc-update.zip" | awk '{print $5, $9}'

# ---------- upload (explicit only) ----------
if [ "$UPLOAD" = 1 ]; then
  say "upload: gh release $TAG"
  gh release upload "$TAG" -R "$GH_REPO" --clobber \
    "$OUT_DIR/$GZ_NAME" "$OUT_DIR/roc-update.zip" "$OUT_DIR/sha256-$(date +%Y%m%d).txt" \
    || die "upload failed"
  echo "uploaded. Remember to update release notes (hashes changed)."
else
  echo "upload skipped (--upload to push to $GH_REPO $TAG)"
  echo "manual: gh release upload $TAG -R $GH_REPO --clobber $OUT_DIR/$GZ_NAME $OUT_DIR/roc-update.zip"
fi

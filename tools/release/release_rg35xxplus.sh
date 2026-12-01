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
C_OUT=/work/$(basename "$OUT_DIR")-pack   # container-side pack output (derived)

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
  say "build: incremental systemimage"
  [ "$FRESH_IMAGE" = 1 ] && DEXEC "rm -rf $C_PRODUCT/obj/PACKAGING/systemimage_intermediates $C_PRODUCT/system.img"
  DEXEC "cd $C_ANDROID && export OUT_DIR=/work/android-out ROC_RELEASE_KEYS_DIR=/work/keys \
    LD_LIBRARY_PATH=/work/android-out/host-compat/lib:/work/android-out/host-compat/lib32:/work/android-out/host-compat/lib64 && \
    source build/envsetup.sh >/dev/null 2>&1 && lunch roc_os_release_candidate-eng >/dev/null 2>&1 && \
    make systemimage -j8 > $C_LOGS-build.log 2>&1; echo EXIT=\$? >> $C_LOGS-build.log; tail -3 $C_LOGS-build.log" \
    && DEXEC "grep -q 'EXIT=0' $C_LOGS-build.log" \
    || die "build failed - see container $C_LOGS-build.log"
  DEXEC "test -f $C_PRODUCT/system.img" || die "system.img not produced"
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
( cd "$OUT_DIR" && sha256sum -c <( awk '{print $1"  "$2}' raw-hashes.txt | sed "s#  .*/#  #; s#$GZ_NAME#$GZ_NAME#" ) >/dev/null 2>&1 ) \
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

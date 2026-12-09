#!/bin/bash
set -eo pipefail
source_root=${1:?Use tools/build_h700_low_pressure.ps1 -Execute}
shift
test "$#" -gt 0
if [ "$1" != H700Magisk31Card ] && [ "$1" != H700BluetoothTF2 ] && [ "$1" != H700CompleteCard ]; then
    root=$(realpath "$source_root")
    test -f "$root/build/envsetup.sh"
    for target in "$@"; do
        if [ "$target" = H700NavigationFix ] && [ "$#" != 1 ]; then
            echo 'H700NavigationFix must run alone; no other build target is permitted' >&2
            exit 2
        fi
        case "$target" in H700Patch5UserTF2|H700Patch5User|systemimage|vendorimage|ramdisk|adbd|vold|services|Settings|SettingsIntelligence|SystemUI|MediaProvider|LatinIME|LeanbackIME|Calendar|DocumentsUI|RGSPLauncher|RGSPNavigation|H700Apps|H700Navigation|H700Input|H700KernelInput|H700Lid|H700Rotation|H700RotationFramework|H700ReleaseImage|H700ReleaseImageMT|H700Arm64Feasibility|H700Arm64Isolated|rgsp_vsync_probe|rgsp_egl_import_probe|hwcomposer.cupid|libsurfaceflinger|PermissionController) ;;
            H700DualAbiWindow|H700DualAbiBoot|H700DualAbiImage|H700DualAbiAudit|H700DualAbiBootEntry|H700DualAbiEntryImage|H700DualAbiHandoff|H700DualAbiHandoffImage|H700DualAbiTestNavigation|H700DualAbiTestImage|H700DualAbiTestAudit|H700DualAbiInteraction|H700DualAbiParity|H700DualAbiParityApps|H700DualAbiParityUi|H700DualAbiParityServices|H700DualAbiParityVold|H700DualAbiParityOverlay|H700DualAbiParityLinkage|H700DualAbiParityVoldAudit|H700DualAbiParitySettingsApi|H700DualAbiParityPayload|H700DualAbiParityStage|H700DualAbiParityFinal|H700DualAbiParitySeal|H700DualAbiParityImage) ;;
            H700DualAbiDefaultsStage|H700DualAbiDefaultsImage|H700AyaspaceInspect|H700AyaspaceCompat|H700ReadinessBuild|H700ReadinessStage|H700ReadinessBrandingAudit|H700QsBrightness|H700Source64Prepare|H700Source64Graph|H700Source64Build|H700Source64Audit|H700Source64Card|H700Source64CardAudit|H700ReleasePrep|H700SourceInventory|H700BuildManifest|H700ReleaseKeys|H700UserPrepare|H700UserGraph|H700UserBuild|H700UserSigningProbe|H700FinalizationProbe|H700NavigationFix) ;;
            *) echo "Unsupported target: $target" >&2; exit 2 ;;
        esac
    done
fi
# Refuse direct, unconstrained execution of this build entry point.
cg=$(awk -F: '$1 == "0" {print $3}' /proc/self/cgroup)
test -n "$cg"
test "$(cat "/sys/fs/cgroup$cg/memory.max")" -le 6442450944
read -r quota period < "/sys/fs/cgroup$cg/cpu.max"
test "$quota" != max
test "$quota" -le "$period"
test "$(awk '/Cpus_allowed_list/ {print $2}' /proc/self/status)" = 0-1
test "$(ps -o ni= -p $$ | tr -d ' ')" = 19
exec 9>/tmp/h700-android10-low-pressure.lock
flock -n 9 || { echo 'Another low-pressure build is running' >&2; exit 1; }
test "$(df -Pk /mnt/d | awk 'NR == 2 {print $4}')" -ge 41943040
test "$(awk '/MemAvailable/ {print $2}' /proc/meminfo)" -ge 6291456
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 GOMAXPROCS=1
# Keep old Soong's Go heap below MemoryHigh during graph regeneration.
# This changes collection frequency; CPU, RAM and swap limits remain unchanged.
export GOGC=50
export JAVA_TOOL_OPTIONS='-Xmx2048m'
export NINJA_ARGS='-j1'
export MAKEFLAGS='-j1'
if [ "$1" = H700CompleteCard ]; then
    shift
    tools_dir=$(dirname "$(realpath "$0")")
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$tools_dir" python3 "$tools_dir/release/h700_patch5_complete_card.py" "$@"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$1" = H700Patch5UserTF2 ]; then
    tools_dir=$(dirname "$(realpath "$0")")
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$tools_dir" python3 "$tools_dir/release/h700_patch5_user_tf2.py" "$source_root" /mnt/d/WSL/H700-images/h700-patch5-user-bt-full-tf2
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$1" = H700Patch5User ]; then
    tools_dir=$(dirname "$(realpath "$0")")
    bash "$tools_dir/public_build/build.sh" "$source_root" "$(dirname "$source_root")/android-out"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$1" = H700BluetoothTF2 ]; then
    shift
    tools_dir=$(dirname "$(realpath "$0")")
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$tools_dir" python3 "$tools_dir/release/h700_bluetooth_tf2.py" "$@"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$1" = H700Magisk31Card ]; then
    shift
    tools_dir=$(dirname "$(realpath "$0")")
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$tools_dir" python3 "$tools_dir/release/package_h700_magisk31.py" "$@"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700NavigationFix ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/build_navigation_fix.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700FinalizationProbe ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/build_finalization_probe.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700UserSigningProbe ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/signing_probe.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && { [ "$1" = H700UserGraph ] || [ "$1" = H700UserBuild ]; }; then
    candidate_tools="$(dirname "$(realpath "$0")")/release"
    PYTHONPATH="$(dirname "$candidate_tools")" python3 "$candidate_tools/prepare_candidate.py"
    export GOGC=10
    export OUT_DIR=/home/lpf/roc-os-user-20261104/out
    export ROC_RELEASE_KEYS_DIR=/home/lpf/.roc-os/keys/production-v1
    export LD_LIBRARY_PATH=/home/lpf/roc-os-source64-20261103/host-compat/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    cd "$root"
    source build/envsetup.sh >/dev/null
    candidate_status=0
    lunch roc_os_release_candidate-user || candidate_status=$?
    if [ "$candidate_status" = 0 ]; then
        candidate_private_policy="$(get_build_var BOARD_PLAT_PRIVATE_SEPOLICY_DIR)"
        candidate_product_private="$(get_build_var PRODUCT_PRIVATE_SEPOLICY_DIRS)"
        candidate_product_public="$(get_build_var PRODUCT_PUBLIC_SEPOLICY_DIRS)"
        if [ "$candidate_private_policy" != "device/softwinner/common/sepolicy/private device/roc/roc_os_release_candidate/sepolicy/private" ] ||
           [ -n "$candidate_product_private$candidate_product_public" ]; then
            echo "USER_PLATFORM_KEYMAP_ROUTE_NOT_SELECTED: $candidate_private_policy; product=$candidate_product_private/$candidate_product_public" >&2
            candidate_status=33
        else
            echo "USER_PLATFORM_KEYMAP_ROUTE_SELECTED; ORIGINAL_BSP_PRIVATE_DIR_RETAINED; NO_PRODUCT_POLICY"
            candidate_copies="$(get_build_var PRODUCT_COPY_FILES)"
            candidate_defaults="$(get_build_var PRODUCT_SYSTEM_DEFAULT_PROPERTIES)"
            python3 "$candidate_tools/check_candidate_copy_plan.py" "$candidate_copies" "$candidate_defaults" || candidate_status=35
        fi
    fi
    candidate_phase=graph
    if [ "$1" = H700UserBuild ]; then candidate_phase=images; fi
    if [ "$candidate_status" = 0 ]; then
        if [ "$candidate_phase" = graph ]; then
            m -j1 nothing || candidate_status=$?
        else
            m -j1 systemimage vendorimage ramdisk || candidate_status=$?
        fi
    fi
    PYTHONPATH="$(dirname "$candidate_tools")" python3 "$candidate_tools/record_candidate.py" "$candidate_status" "$candidate_phase"
    test "$candidate_status" = 0
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700UserPrepare ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/prepare_candidate.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReleaseKeys ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/create_keys.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700BuildManifest ]; then
    PYTHONPATH="$(dirname "$(realpath "$0")")" python3 "$(dirname "$(realpath "$0")")/release/build_commands.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && { [ "$1" = H700ReleasePrep ] || [ "$1" = H700SourceInventory ]; }; then
    python3 "$(dirname "$(realpath "$0")")/release/run.py" "$1"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700Source64CardAudit ]; then
    python3 "$(dirname "$(realpath "$0")")/source64/verify_card.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700Source64Card ]; then
    python3 "$(dirname "$(realpath "$0")")/source64/package_card.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700Source64Audit ]; then
    python3 "$(dirname "$(realpath "$0")")/source64/audit_images.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && { [ "$1" = H700Source64Prepare ] || [ "$1" = H700Source64Graph ] || [ "$1" = H700Source64Build ]; }; then
    python3 "$(dirname "$(realpath "$0")")/source64/prepare.py"
    python3 "$(dirname "$(realpath "$0")")/source64/check_round2.py"
    if [ "$1" != H700Source64Prepare ]; then
        export GOGC=10
        export OUT_DIR=/home/lpf/roc-os-source64-20261103/out
        export LD_LIBRARY_PATH=/home/lpf/roc-os-source64-20261103/host-compat/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
        cd "$root"
        source build/envsetup.sh >/dev/null
        lunch roc_os_source64-eng
        source64_rc=0
        if [ "$1" = H700Source64Graph ]; then
            m -j1 nothing || source64_rc=$?
            source64_phase=graph
        else
            m -j1 systemimage vendorimage ramdisk || source64_rc=$?
            source64_phase=images
        fi
        python3 "$(dirname "$(realpath "$0")")/source64/record.py" "$source64_phase" "$source64_rc"
        test "$source64_rc" = 0
    fi
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700QsBrightness ]; then
    python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --prototype-interaction-only --interaction-label qs-brightness --interaction-version 13
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReadinessBuild ]; then
    export GOGC=10
    python3 "$(dirname "$(realpath "$0")")/readiness/prepare.py"
    export OUT_DIR=/home/lpf/h700-dualabi-prototype-20261030/out
    cd "$root"
    source build/envsetup.sh >/dev/null
    lunch h700_rgsp64proto-eng
    m -j1 android.hardware.light@2.0-service.h700
    python3 "$(dirname "$(realpath "$0")")/readiness/audit.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReadinessStage ]; then
    python3 "$(dirname "$(realpath "$0")")/readiness/stage.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReadinessBrandingAudit ]; then
    python3 "$(dirname "$(realpath "$0")")/readiness/audit_branding.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700AyaspaceInspect ]; then
    python3 "$(dirname "$(realpath "$0")")/ayaspace2/audit_apk.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700AyaspaceCompat ]; then
    python3 "$(dirname "$(realpath "$0")")/ayaspace2/build.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiDefaultsStage ]; then
    python3 "$(dirname "$(realpath "$0")")/interaction/seal_defaults.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiDefaultsImage ]; then
    python3 "$(dirname "$(realpath "$0")")/interaction/package_test2.py" --factory-defaults
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParitySeal ]; then
    python3 "$(dirname "$(realpath "$0")")/interaction/seal_stage.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityFinal ]; then
    python3 "$(dirname "$(realpath "$0")")/interaction/finalize_stage.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityImage ]; then
    python3 "$(dirname "$(realpath "$0")")/interaction/package_test2.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityStage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/prepare_stage.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityPayload ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/prepare_payload64.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParitySettingsApi ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/build_parity_settings_api.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityVoldAudit ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/audit_vold64.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityLinkage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/audit_parity_apis.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityOverlay ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/build_parity_overlay.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityServices ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/build_parity_services.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityUi ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/build_parity_systemui.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParityApps ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/build_parity_apps.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiParity ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/interaction/audit_parity.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiInteraction ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --prototype-interaction-only --interaction-label native-parity --interaction-version 12
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiTestAudit ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/audit_h700_dualabi_test1.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiTestNavigation ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --prototype-navigation-only
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiTestImage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_dualabi_test1.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiHandoffImage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_dualabi_entry_image.py" --handoff-p1b
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiHandoff ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/prepare_h700_dualabi_handoff.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiEntryImage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_dualabi_entry_image.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiBootEntry ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/prepare_h700_dualabi_boot_entry.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiAudit ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/audit_h700_dualabi_image.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700DualAbiImage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_dualabi_prototype.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && { [ "$1" = H700DualAbiWindow ] || [ "$1" = H700DualAbiBoot ] || [ "$1" = H700DualAbiParityVold ]; }; then
    # The dual-arch graph has more live Go data. Collect sooner instead of
    # raising MemoryHigh/MemoryMax or allowing extra CPUs.
    export GOGC=10
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/prepare_h700_dualabi_product.py"
    export OUT_DIR=/home/lpf/h700-dualabi-prototype-20261030/out
    cd "$root"
    source build/envsetup.sh >/dev/null
    lunch h700_rgsp64proto-eng
    if [ "$1" = H700DualAbiWindow ]; then
        m -j1 h700_window_probe gralloc.h700proto android.hardware.graphics.mapper@2.0-impl-2.1 linker libc.bootstrap libdl.bootstrap libm.bootstrap libGLESv1_CM libz H700AbiProbe64
        python3 "$(dirname "$(realpath "$0")")/build_h700_dualabi_bundle.py"
    elif [ "$1" = H700DualAbiParityVold ]; then
        python3 "$(dirname "$(realpath "$0")")/interaction/check_vold_source.py"
        m -j1 vold
    else
        m -j1 init_second_stage adbd H700AbiProbe64
    fi
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700Arm64Isolated ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/prepare_h700_arm64_runtime.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700Arm64Feasibility ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/build_h700_arm64_feasibility.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReleaseImageMT ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_v6b.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700ReleaseImage ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/package_h700_v6a.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700RotationFramework ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/build_h700_rotation_framework.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && [ "$1" = H700KernelInput ]; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    python3 "$(dirname "$(realpath "$0")")/build_h700_kernel_input.py"
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
if [ "$#" = 1 ] && { [ "$1" = H700Apps ] || [ "$1" = H700Input ] || [ "$1" = H700Navigation ] || [ "$1" = H700Lid ] || [ "$1" = H700Rotation ]; }; then
    echo "LOW_PRESSURE_START=$(date -Is)"
    if [ "$1" = H700Rotation ]; then
        python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --rotation-only
    elif [ "$1" = H700Lid ]; then
        python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --lid-only
    elif [ "$1" = H700Input ]; then
        python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --input-only
    elif [ "$1" = H700Navigation ]; then
        python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root" --navigation-only
    else
        python3 "$(dirname "$(realpath "$0")")/build_h700_apps.py" --source "$root"
    fi
    echo "LOW_PRESSURE_COMPLETE=$(date -Is)"
    exit 0
fi
cd "$root"
source build/envsetup.sh >/dev/null
lunch h700_rgsp-eng
echo "LOW_PRESSURE_START=$(date -Is)"
taskset -pc $$
m -j1 "$@"
echo "LOW_PRESSURE_COMPLETE=$(date -Is)"

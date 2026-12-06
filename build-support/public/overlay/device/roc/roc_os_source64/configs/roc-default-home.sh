#!/system/bin/sh
# One-shot default HOME = AT4K (com.overdevs.at4k) on a fresh userdata.
# Runs once, records a marker, and never overrides a later user choice.
set -u
export PATH=/system/bin:/vendor/bin
[ "$(getprop ro.product.device)" = rgsp ] || exit 0
[ "$(getprop sys.boot_completed)" = 1 ] || exit 0
# China-reachable captive portal probes + regulatory country (idempotent,
# applied on every boot before the one-shot marker gate).
settings put global captive_portal_http_url http://connect.rom.miui.com/generate_204
settings put global captive_portal_https_url https://connect.rom.miui.com/generate_204
settings put global captive_portal_fallback_url http://wifi.vivo.com.cn/generate_204
settings put global wifi_country_code CN

state=/data/local/roc-default-home
marker=$state/complete-v1
[ -f "$marker" ] && exit 0
[ "$(am get-current-user)" = 0 ] || exit 0
pkg=com.overdevs.at4k
pm path "$pkg" | grep -q '^package:' || exit 0
umask 077
mkdir -p "$state"
mkdir "$state/lock" 2>/dev/null || exit 0
trap 'rmdir "$state/lock"' EXIT
cmd role add-role-holder android.app.role.HOME "$pkg"
resolved=$(cmd package resolve-activity --brief --user 0 \
    -a android.intent.action.MAIN -c android.intent.category.HOME | tail -n 1)
case "$resolved" in
    "$pkg"/*)
        printf 'at4k\n' > "$state/complete-v1.tmp"
        mv "$state/complete-v1.tmp" "$marker"
        echo "ROC_DEFAULT_HOME=at4k ($resolved)"
        ;;
    *)
        echo "ROC_DEFAULT_HOME=skipped (resolved=$resolved)"
        ;;
esac
exit 0

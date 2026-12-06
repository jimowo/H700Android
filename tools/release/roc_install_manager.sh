#!/system/bin/sh
# Magisk runs executable service.d scripts in late_start mode.
payload=/data/adb/roc-firstboot/Magisk-v31.1.apk
for attempt in $(seq 1 180); do
    [ "$(getprop sys.boot_completed)" = 1 ] && break
    sleep 2
done
[ "$(getprop sys.boot_completed)" = 1 ] || exit 1
path=$(pm path --user 0 com.topjohnwu.magisk)
case "$path" in
    package:/data/app/*) ;;
    "") size=$(wc -c < "$payload") || exit 1
        pm install --user 0 -S "$size" < "$payload" || exit 1
        case "$(pm path --user 0 com.topjohnwu.magisk)" in
            package:/data/app/*) ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
rm -f "$payload" && rm -f /data/adb/service.d/40-roc-install-manager.sh

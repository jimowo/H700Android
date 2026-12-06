#!/system/bin/sh
for attempt in $(seq 1 180); do
    [ "$(getprop sys.boot_completed)" = 1 ] && break
    sleep 2
done
[ "$(getprop sys.boot_completed)" = 1 ] || exit 1
/system/bin/sh /system/bin/rgsp-navigation-defaults.sh || exit 1
/system/bin/sh /system/bin/roc-default-home.sh || exit 1
[ -f /data/local/roc-default-home/complete-v1 ] || exit 1
rm -f /data/adb/service.d/50-roc-patch5-setup.sh

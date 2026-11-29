# The stock boot uses Android's init directly. A Magisk-patched first stage
# leaves its executable and assets on a separate tmpfs in the old ramdisk.
ROC_NEXT_INIT=/init
if awk '$1 == "magisk" && $2 == "/data" && $3 == "tmpfs" { found=1 } END { exit !found }' /proc/mounts; then
    # Keep the real TF1 filesystem underneath. Magisk unmounts the temporary
    # /data after setting up /sbin, before handing off to Android's real init.
    roc_data_devno=$(cat "/sys/class/block/${DATA_DEV##*/}/dev")
    if awk -v dev="$roc_data_devno" '$3 == dev && $5 == "/android-root/data" {
            for (i=7; i<NF; i++) if ($i == "-" && $(i+1) == "ext4") found=1
        } END { exit !found }' /proc/self/mountinfo &&
            [ -x /data/magiskinit ] && [ -s /data/.backup/.magisk ] &&
            [ -s /data/overlay.d/sbin/magisk.xz ] && [ -s /data/overlay.d/sbin/init-ld.xz ]; then
        exec 3>>"$LOG"
        if mount -o move /data /android-root/data; then
            ROC_NEXT_INIT=/data/magiskinit
            echo '[roc-magisk] staged temporary /data; starting Magisk second stage' >&3
        else
            echo '[roc-magisk] could not move temporary /data; starting Android init' >&3
        fi
        exec 3>&-
    else
        echo '[roc-magisk] incomplete first stage or unexpected TF1 mount; starting Android init' >> "$LOG"
    fi
fi

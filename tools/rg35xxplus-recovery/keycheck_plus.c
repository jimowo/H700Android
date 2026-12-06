/*
 * keycheck - RG35XX Plus entry gate for the ROC OS ramdisk recovery.
 *
 * Derived from gtr85566-coder/rocosrg35xxhrecovery (keycheck.c).
 * Live getevent capture on the RG35XX Plus confirms the physical L1 and R1
 * report as BTN_WEST (308) and BTN_Z (309) - the same codes as the -H, and
 * NOT the TL/TR codes suggested by the Android-side keylayout file. The A
 * and Y buttons report BTN_SOUTH/BTN_NORTH, so there is no accidental
 * overlap with this pair.
 *
 * Exit 0 if L1+R1 are held together, 1 otherwise. Polls for ~4 seconds.
 */
#include <linux/input.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>

#define BIT(a, n) ((a)[(n) / 8] & (1 << ((n) % 8)))

#define COMBO_A BTN_WEST
#define COMBO_B BTN_Z

int main(void)
{
    char path[32];
    int i;

    for (i = 0; i < 40; i++) {
        int pad = 0;
        int partial = 0;
        int d;
        for (d = 0; d < 16; d++) {
            unsigned char cap[KEY_MAX / 8 + 1];
            unsigned char cur[KEY_MAX / 8 + 1];
            int fd;
            snprintf(path, sizeof(path), "/dev/input/event%d", d);
            fd = open(path, O_RDONLY | O_NONBLOCK);
            if (fd < 0)
                continue;
            memset(cap, 0, sizeof(cap));
            memset(cur, 0, sizeof(cur));
            if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(cap)), cap) < 0 ||
                ioctl(fd, EVIOCGKEY(sizeof(cur)), cur) < 0) {
                close(fd);
                continue;
            }
            if (BIT(cap, COMBO_A) && BIT(cap, COMBO_B)) {
                pad = 1;
                if (BIT(cur, COMBO_A) && BIT(cur, COMBO_B)) {
                    close(fd);
                    return 0;
                }
                if (BIT(cur, COMBO_A) || BIT(cur, COMBO_B))
                    partial = 1;
            }
            close(fd);
        }
        if (pad && !partial)
            return 1;
        usleep(100000);
    }
    return 1;
}

// SPDX-License-Identifier: MPL-2.0
// P14e: dump evdev capabilities of one node via ioctls (works on real
// kernel nodes and on preload virtual nodes). Prints CAP lines in the
// same format as uhid_ps_probe for differential comparison.
#define _GNU_SOURCE
#include <linux/input.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: evdev_caps_check <node>\n"); return 1; }
    const char *node = argv[1];
    int fd = -1;
    for (int i = 0; i < 100 && fd < 0; i++) {
        fd = open(node, O_RDONLY);
        if (fd < 0) usleep(20000);
    }
    if (fd < 0) { printf("CAP node=%s open-failed errno=%d\n", node, errno); return 1; }
    struct input_id id;
    if (ioctl(fd, EVIOCGID, &id) == 0)
        printf("CAP node=%s id bustype=0x%04x vendor=0x%04x product=0x%04x version=0x%04x\n",
               node, id.bustype, id.vendor, id.product, id.version);
    char name[256] = "";
    if (ioctl(fd, EVIOCGNAME(sizeof(name)), name) > 0) printf("CAP node=%s name=%s\n", node, name);
    char uniq[256] = "";
    if (ioctl(fd, EVIOCGUNIQ(sizeof(uniq)), uniq) > 0) printf("CAP node=%s uniq=%s\n", node, uniq);
    unsigned types[] = {EV_KEY, EV_REL, EV_ABS, EV_MSC, EV_SW, EV_LED, EV_SND, EV_FF};
    for (unsigned t = 0; t < sizeof(types) / sizeof(types[0]); t++) {
        unsigned char bits[128] = {};
        long rc = ioctl(fd, EVIOCGBIT(types[t], sizeof(bits)), bits);
        if (rc <= 0) continue;
        printf("CAP node=%s bits type=%u codes=", node, types[t]);
        int first = 1;
        int nbytes = (int)rc;
        if (nbytes > 128) nbytes = 128;
        for (int code = 0; code < nbytes * 8; code++) {
            if (bits[code / 8] & (1 << (code % 8))) {
                printf("%s%d", first ? "" : ",", code);
                first = 0;
            }
        }
        printf("\n");
    }
    unsigned char props[16] = {};
    if (ioctl(fd, EVIOCGPROP(sizeof(props)), props) > 0) {
        printf("CAP node=%s props=", node);
        int first = 1;
        for (int code = 0; code < 128; code++) {
            if (props[code / 8] & (1 << (code % 8))) {
                printf("%s%d", first ? "" : ",", code);
                first = 0;
            }
        }
        printf("\n");
    }
    for (int code = 0; code < 0x40; code++) {
        struct input_absinfo ai;
        if (ioctl(fd, EVIOCGABS(code), &ai) == 0) {
            printf("CAP node=%s abs code=%d min=%d max=%d fuzz=%d flat=%d resolution=%d value=%d\n",
                   node, code, ai.minimum, ai.maximum, ai.fuzz, ai.flat, ai.resolution, ai.value);
        }
    }
    {
        int slotvals[3] = {ABS_MT_TRACKING_ID, -99, -99};
        long rc = ioctl(fd, EVIOCGMTSLOTS(sizeof(slotvals)), slotvals);
        printf("CAP node=%s mtslots rc=%ld tracking=%d,%d errno=%d\n", node, rc, slotvals[1], slotvals[2], errno);
    }
    close(fd);
    return 0;
}

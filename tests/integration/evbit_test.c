/* SPDX-License-Identifier: MPL-2.0 */
/* P2: EVIOCGBIT bounds and errno consistency. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDWR);
    if (fd < 0) return 1;
    unsigned char bits[8];
    int rc = ioctl(fd, EVIOCGBIT(0, sizeof(bits)), bits);
    if (rc != (int)sizeof(bits)) { printf("BAD_LEN %d errno=%d\n", rc, errno); return 1; }
    if (!(bits[0] & (1u << EV_SYN))) return 1;
    if (!(bits[0] & (1u << EV_KEY))) return 1;
    if (!(bits[0] & (1u << EV_ABS))) return 1;
    if (argc > 2 && strcmp(argv[2], "ff") == 0) {
        if (!(bits[EV_FF / 8] & (1u << (EV_FF % 8)))) return 1;
    }
    for (int len = 1; len <= 3; len++) {
        unsigned char buf[8];
        memset(buf, 0xAA, sizeof(buf));
        rc = ioctl(fd, EVIOCGBIT(0, len), buf);
        if (rc != len) { printf("BAD_SHORT %d rc=%d\n", len, rc); return 1; }
        for (int i = len; i < 8; i++) {
            if (buf[i] != 0xAA) { printf("CANARY %d %d\n", len, i); return 1; }
        }
    }
    errno = 0;
    rc = ioctl(fd, EVIOCGBIT(0, 0), bits);
    if (rc != -1 || errno != EINVAL) { printf("BAD_ZERO rc=%d errno=%d\n", rc, errno); return 1; }
    close(fd);
    printf("evbit ok\n");
    return 0;
}
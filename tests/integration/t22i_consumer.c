/* SPDX-License-Identifier: MPL-2.0 */
/* T22i consumer: 17 timeouts then success on the same handle. */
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
    for (int i = 0; i < 18; i++) {
        struct ff_effect fx; memset(&fx, 0, sizeof(fx));
        fx.id = -1; fx.type = FF_RUMBLE; fx.u.rumble.strong_magnitude = 24576; fx.replay.length = 100;
        if (ioctl(fd, EVIOCSFF, &fx) < 0) {
            if (i < 17) {
                if (errno != EIO) { printf("BAD_ERRNO %d at %d\n", errno, i); return 1; }
                continue;
            }
            printf("SFF_ERR %d at %d\n", errno, i); return 1;
        }
        if (i < 17) { printf("UNEXPECTED_OK at %d\n", i); return 1; }
        printf("SFF %d\n", fx.id);
    }
    close(fd);
    return 0;
}
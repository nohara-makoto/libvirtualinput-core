/* SPDX-License-Identifier: MPL-2.0 */
/* T22b RED: EVIOCSFF must fail with EINVAL when producer returns -EINVAL. */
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
    struct ff_effect fx; memset(&fx, 0, sizeof(fx));
    fx.id = -1; fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 24576; fx.u.rumble.weak_magnitude = 4096; fx.replay.length = 100;
    for (int i = 0; i < 17; i++) {
        memset(&fx, 0, sizeof(fx));
        fx.id = -1; fx.type = FF_RUMBLE;
        fx.u.rumble.strong_magnitude = 24576; fx.u.rumble.weak_magnitude = 4096; fx.replay.length = 100;
        if (ioctl(fd, EVIOCSFF, &fx) == 0) { fprintf(stderr, "expected EINVAL at %d\n", i); return 1; }
        if (errno != EINVAL) { fprintf(stderr, "errno=%s at %d\n", strerror(errno), i); return 1; }
    }
    printf("SFF_ERR EINVAL x17\n");
    memset(&fx, 0, sizeof(fx));
    fx.id = -1; fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 24576; fx.u.rumble.weak_magnitude = 4096; fx.replay.length = 100;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) { fprintf(stderr, "final EVIOCSFF: %s\n", strerror(errno)); return 1; }
    printf("SFF %d\n", fx.id);
    close(fd);
    return 0;
}
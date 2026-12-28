/* SPDX-License-Identifier: MPL-2.0 */
/* T22l: ff_effects_max=10 variable effect slots. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int upload(int fd, int id) {
    struct ff_effect fx; memset(&fx, 0, sizeof(fx));
    fx.id = id; fx.type = FF_RUMBLE; fx.u.rumble.strong_magnitude = 1000; fx.replay.length = 10;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) return -errno;
    return fx.id;
}

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDWR);
    if (fd < 0) return 1;
    int effects = 0;
    if (ioctl(fd, EVIOCGEFFECTS, &effects) < 0) return 1;
    if (effects != 10) { printf("BAD_EFFECTS %d\n", effects); return 1; }
    for (int i = 0; i < 10; i++) {
        if (upload(fd, -1) < 0) { printf("UPLOAD_FAIL %d errno=%d\n", i, errno); return 1; }
    }
    if (upload(fd, -1) != -ENOSPC) { printf("NO_ENOSPC\n"); return 1; }
    if (ioctl(fd, EVIOCRMFF, 0) < 0) return 1;
    if (upload(fd, -1) < 0) { printf("REUSE_FAIL\n"); return 1; }
    close(fd);
    printf("effects10 ok\n");
    return 0;
}
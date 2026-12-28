/* SPDX-License-Identifier: MPL-2.0 */
/* T22k consumer: upload then erase. */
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
    fx.id = -1; fx.type = FF_RUMBLE; fx.u.rumble.strong_magnitude = 24576; fx.replay.length = 100;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) { printf("SFF_ERR %d\n", errno); return 1; }
    printf("SFF %d\n", fx.id); fflush(stdout);
    if (ioctl(fd, EVIOCRMFF, fx.id) < 0) { printf("ERASE_ERR %d\n", errno); return 1; }
    printf("ERASE %d\n", fx.id);
    close(fd);
    return 0;
}
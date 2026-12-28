/* SPDX-License-Identifier: MPL-2.0 */
/* T22d RED: update effect id 0 and play/stop both ids. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int upload(int fd, int id) {
    struct ff_effect fx; memset(&fx, 0, sizeof(fx));
    fx.id = id; fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = (id < 0) ? 24576 : 32768;
    fx.u.rumble.weak_magnitude = 4096;
    fx.replay.length = (id < 0) ? 100 : 200;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) { fprintf(stderr, "sff: %s\n", strerror(errno)); return -1; }
    printf("SFF %d\n", fx.id); fflush(stdout);
    return fx.id;
}
int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDWR);
    if (fd < 0) return 1;
    int id = upload(fd, -1);
    if (id < 0) return 1;
    if (upload(fd, id) < 0) return 1;
    struct input_event play; memset(&play, 0, sizeof(play));
    play.type = EV_FF; play.code = (uint16_t)id; play.value = 1;
    if (write(fd, &play, sizeof(play)) != (ssize_t)sizeof(play)) return 1;
    printf("PLAY %d 1\n", id);
    play.value = 0;
    if (write(fd, &play, sizeof(play)) != (ssize_t)sizeof(play)) return 1;
    printf("STOP %d 0\n", id);
    close(fd);
    return 0;
}
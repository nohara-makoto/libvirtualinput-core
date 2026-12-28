/* SPDX-License-Identifier: MPL-2.0 */
/* T22c RED: erase handshake and EV_FF play/stop. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDWR);
    if (fd < 0) return 1;
    struct ff_effect fx; memset(&fx, 0, sizeof(fx));
    fx.id = -1; fx.type = FF_RUMBLE; fx.u.rumble.strong_magnitude = 24576; fx.u.rumble.weak_magnitude = 4096; fx.replay.length = 100;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) { fprintf(stderr, "sff: %s\n", strerror(errno)); return 1; }
    printf("SFF %d\n", fx.id); fflush(stdout);
    struct input_event play; memset(&play, 0, sizeof(play));
    play.type = EV_FF; play.code = (uint16_t)fx.id; play.value = 1;
    if (write(fd, &play, sizeof(play)) != (ssize_t)sizeof(play)) return 1;
    printf("PLAY %d 1\n", fx.id);
    play.value = 0; write(fd, &play, sizeof(play));
    printf("STOP %d 0\n", fx.id);
    if (ioctl(fd, EVIOCRMFF, fx.id) < 0) { fprintf(stderr, "erase: %s\n", strerror(errno)); return 1; }
    printf("ERASE %d\n", fx.id);
    close(fd);
    return 0;
}
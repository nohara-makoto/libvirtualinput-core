/* SPDX-License-Identifier: MPL-2.0 */
/* T22 RED: standard uinput FF consumer. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int upload(int fd, int id, int expect_err) {
    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = id;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 24576;
    fx.u.rumble.weak_magnitude = 4096;
    fx.replay.length = 100;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) {
        if (expect_err && errno == EINVAL) { printf("SFF_ERR EINVAL\n"); return 0; }
        fprintf(stderr, "EVIOCSFF: %s\n", strerror(errno));
        return -1;
    }
    if (expect_err) { fprintf(stderr, "expected EINVAL\n"); return -1; }
    printf("SFF %d\n", fx.id);
    return fx.id;
}

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int expect_err = argc > 2 && strcmp(argv[2], "err") == 0;
    int fd = open(node, O_RDWR);
    if (fd < 0) { fprintf(stderr, "open %s: %s\n", node, strerror(errno)); return 1; }

    int id1 = upload(fd, -1, expect_err);
    if (id1 < 0) return 1;
    if (expect_err) { close(fd); return 0; }

    struct input_event play;
    memset(&play, 0, sizeof(play));
    play.type = EV_FF;
    play.code = (uint16_t)id1;
    play.value = 1;
    write(fd, &play, sizeof(play));
    printf("PLAY %d 1\n", id1);
    play.value = 0;
    write(fd, &play, sizeof(play));
    printf("STOP %d 0\n", id1);

    int id2 = upload(fd, 0, 0); /* update old effect id 0 */
    if (id2 < 0) return 1;

    play.code = (uint16_t)id2;
    play.value = 1;
    write(fd, &play, sizeof(play));
    printf("PLAY %d 1\n", id2);
    play.value = 0;
    write(fd, &play, sizeof(play));
    printf("STOP %d 0\n", id2);

    if (ioctl(fd, EVIOCRMFF, id2) < 0) { fprintf(stderr, "erase: %s\n", strerror(errno)); return 1; }
    printf("ERASE %d\n", id2);
    close(fd);
    return 0;
}
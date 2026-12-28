/* SPDX-License-Identifier: MPL-2.0 */
/* P3a: FF_RUMBLE upload/play/stop/erase and feedback. */
#define _GNU_SOURCE
#include "virtualinput.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int failures;
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAIL %d: %s (errno=%s)\n", __LINE__, #c, strerror(errno)); failures++; } } while (0)

static int wait_feedback(vi_context *ctx, int fd, vi_feedback *fb) {
    for (int i = 0; i < 100; i++) {
        struct pollfd p = { .fd = fd, .events = POLLIN };
        if (poll(&p, 1, 100) > 0) {
            if (vi_next_feedback(ctx, fb, sizeof(*fb)) == 0) return 0;
        }
    }
    return -1;
}

int main(void) {
    vi_options opt = { .struct_size = sizeof(opt), .abi_version = 1 };
    vi_context *ctx = NULL;
    CHECK(vi_connect(&opt, &ctx) == 0);
    vi_device_id pad = 0;
    CHECK(vi_create_profile(ctx, "xbox360-compatible-v1", &pad) == 0);
    int ffd = vi_get_poll_fd(ctx);
    CHECK(ffd >= 0);

    char node[64];
    snprintf(node, sizeof(node), "/dev/input/event%u", 1000 + 2 * (pad - 1));
    int fd = open(node, O_RDWR);
    CHECK(fd >= 0);
    int effects = 0;
    CHECK(ioctl(fd, EVIOCGEFFECTS, &effects) == 0);
    CHECK(effects == 16);

    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = -1;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 32768;
    fx.u.rumble.weak_magnitude = 8192;
    fx.replay.length = 200;
    fx.replay.delay = 0;
    CHECK(ioctl(fd, EVIOCSFF, &fx) == 0);
    CHECK(fx.id >= 0 && fx.id < 16);

    struct input_event play;
    memset(&play, 0, sizeof(play));
    play.type = EV_FF;
    play.code = (uint16_t)fx.id;
    play.value = 1;
    CHECK(write(fd, &play, sizeof(play)) == (ssize_t)sizeof(play));

    vi_feedback fb;
    CHECK(wait_feedback(ctx, ffd, &fb) == 0);
    CHECK(fb.device_id == pad);
    CHECK(fb.strong > 0);

    play.value = 0;
    CHECK(write(fd, &play, sizeof(play)) == (ssize_t)sizeof(play));
    CHECK(wait_feedback(ctx, ffd, &fb) == 0);
    CHECK(fb.strong == 0 && fb.weak == 0);

    CHECK(ioctl(fd, EVIOCRMFF, fx.id) == 0);
    close(fd);

    /* A device without FF must not advertise it. */
    vi_device_desc d;
    memset(&d, 0, sizeof(d));
    d.struct_size = sizeof(d);
    d.abi_version = 1;
    d.kind = 1;
    d.name = "No FF pad";
    d.bustype = 0x03;
    d.vendor = 0x045e;
    d.product = 0x028e;
    d.version = 0x0114;
    d.ff_effects_max = 0;
    vi_device_id pad2 = 0;
    CHECK(vi_create(ctx, &d, &pad2) == 0);
    char node2[64];
    snprintf(node2, sizeof(node2), "/dev/input/event%u", 1000 + 2 * (pad2 - 1));
    int fd2 = open(node2, O_RDWR);
    CHECK(fd2 >= 0);
    effects = 99;
    CHECK(ioctl(fd2, EVIOCGEFFECTS, &effects) == 0);
    CHECK(effects == 0);
    close(fd2);
    vi_destroy(ctx, pad2);

    /* Multi-device separation: a second FF pad reports its own id. */
    vi_device_id pad3 = 0;
    CHECK(vi_create_profile(ctx, "xbox360-compatible-v1", &pad3) == 0);
    char node3[64];
    snprintf(node3, sizeof(node3), "/dev/input/event%u", 1000 + 2 * (pad3 - 1));
    int fd3 = open(node3, O_RDWR);
    CHECK(fd3 >= 0);
    struct ff_effect fx3;
    memset(&fx3, 0, sizeof(fx3));
    fx3.id = -1;
    fx3.type = FF_RUMBLE;
    fx3.u.rumble.strong_magnitude = 16384;
    fx3.replay.length = 100;
    CHECK(ioctl(fd3, EVIOCSFF, &fx3) == 0);
    struct input_event play3;
    memset(&play3, 0, sizeof(play3));
    play3.type = EV_FF;
    play3.code = (uint16_t)fx3.id;
    play3.value = 1;
    CHECK(write(fd3, &play3, sizeof(play3)) == (ssize_t)sizeof(play3));
    int got3 = 0;
    for (int i = 0; i < 10; i++) {
        if (wait_feedback(ctx, ffd, &fb) == 0 && fb.device_id == pad3) { got3 = 1; break; }
    }
    CHECK(got3);
    close(fd3);
    vi_destroy(ctx, pad3);

    vi_destroy(ctx, pad);
    vi_disconnect(ctx);
    if (failures) return 1;
    printf("ff ok\n");
    return 0;
}
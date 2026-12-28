/* SPDX-License-Identifier: MPL-2.0 */
/* P11 kernel FF timing (preload evdev path): delay/length/repeat/stop.
 * Reference: Linux v6.12 ff-memless.c (hid-nintendo uses memless).
 *   - replay.delay defers the start; output is silent before play_at.
 *   - replay.length is one iteration; 0 = plays until explicitly stopped.
 *   - EV_FF value is the repeat count, with delay between iterations.
 *   - explicit stop during the delay cancels the pending start.
 * Driven through EVIOCSFF + write(EV_FF) on the virtual evdev node and
 * observed via the C ABI feedback channel (producer side). */
#define _GNU_SOURCE
#include "virtualinput.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

static int failures;
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAIL %d: %s (errno=%s)\n", __LINE__, #c, strerror(errno)); failures++; } } while (0)

static long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

/* Wait up to timeout_ms for a feedback packet; 0 ok, -1 timeout. */
static int wait_feedback(vi_context *ctx, int fd, vi_feedback *fb, long timeout_ms) {
    long end = mono_ms() + timeout_ms;
    for (;;) {
        long rem = end - mono_ms();
        if (rem <= 0) return -1;
        struct pollfd p = { .fd = fd, .events = POLLIN };
        int slice = rem > 100 ? 100 : (int)rem;
        if (poll(&p, 1, slice) > 0 && (p.revents & POLLIN)) {
            if (vi_next_feedback(ctx, fb, sizeof(*fb)) == 0) return 0;
        }
    }
}

static int expect_fb(vi_context *ctx, int fd, unsigned s, unsigned w, long timeout_ms, const char *what) {
    vi_feedback fb;
    if (wait_feedback(ctx, fd, &fb, timeout_ms) != 0) {
        fprintf(stderr, "FAIL timeout waiting %s (expected strong=%u weak=%u)\n", what, s, w);
        failures++;
        return -1;
    }
    if ((unsigned)fb.strong != s || (unsigned)fb.weak != w) {
        fprintf(stderr, "FAIL %s: got strong=%u weak=%u expected %u/%u\n",
                what, (unsigned)fb.strong, (unsigned)fb.weak, s, w);
        failures++;
        return -1;
    }
    printf("ok %s -> %u/%u\n", what, s, w);
    return 0;
}

/* Consume transient packets produced by erase/stop between stages. */
static void drain_silent(vi_context *ctx, int fd) {
    vi_feedback fb;
    while (wait_feedback(ctx, fd, &fb, 250) == 0) {
        printf("ok drain -> %u/%u\n", (unsigned)fb.strong, (unsigned)fb.weak);
    }
}

static int expect_no_fb(vi_context *ctx, int fd, long window_ms, const char *what) {
    vi_feedback fb;
    if (wait_feedback(ctx, fd, &fb, window_ms) == 0) {
        fprintf(stderr, "FAIL %s: unexpected feedback strong=%u weak=%u\n",
                what, (unsigned)fb.strong, (unsigned)fb.weak);
        failures++;
        return -1;
    }
    printf("ok %s (silent)\n", what);
    return 0;
}

static struct ff_effect make_fx(int strong, int weak, int length, int delay) {
    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = -1;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = (unsigned short)strong;
    fx.u.rumble.weak_magnitude = (unsigned short)weak;
    fx.replay.length = (unsigned short)length;
    fx.replay.delay = (unsigned short)delay;
    return fx;
}

static void play_ev(int fd, int id, int value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = (unsigned short)id;
    ev.value = value;
    CHECK(write(fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev));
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

    /* 1) Delayed start and timed expiry. */
    struct ff_effect fx = make_fx(11111, 22222, 800, 500);
    CHECK(ioctl(fd, EVIOCSFF, &fx) == 0);
    if (fx.id >= 0) {
        play_ev(fd, fx.id, 1);
        expect_fb(ctx, ffd, 0, 0, 2000, "delay: silent at play");
        expect_fb(ctx, ffd, 11111, 22222, 3000, "delay: starts after delay");
        expect_fb(ctx, ffd, 0, 0, 3000, "delay: expires after length");
        CHECK(ioctl(fd, EVIOCRMFF, fx.id) == 0);
        drain_silent(ctx, ffd);
    }

    /* 2) length 0: plays until explicitly stopped (ff-memless). */
    fx = make_fx(3333, 4444, 0, 0);
    int len0_ok = (ioctl(fd, EVIOCSFF, &fx) == 0);
    CHECK(len0_ok);
    if (len0_ok && fx.id >= 0) {
        play_ev(fd, fx.id, 1);
        expect_fb(ctx, ffd, 3333, 4444, 2000, "len0: starts");
        expect_no_fb(ctx, ffd, 900, "len0: does not expire");
        play_ev(fd, fx.id, 0);
        expect_fb(ctx, ffd, 0, 0, 2000, "len0: explicit stop");
        CHECK(ioctl(fd, EVIOCRMFF, fx.id) == 0);
        drain_silent(ctx, ffd);
    }

    /* 3) Repeat count 2 (EV_FF value passthrough) with delay between runs. */
    fx = make_fx(4444, 5555, 300, 300);
    CHECK(ioctl(fd, EVIOCSFF, &fx) == 0);
    if (fx.id >= 0) {
        play_ev(fd, fx.id, 2);
        expect_fb(ctx, ffd, 0, 0, 2000, "repeat: silent during first delay");
        expect_fb(ctx, ffd, 4444, 5555, 3000, "repeat: first iteration");
        expect_fb(ctx, ffd, 0, 0, 3000, "repeat: silent gap");
        expect_fb(ctx, ffd, 4444, 5555, 3000, "repeat: second iteration");
        expect_fb(ctx, ffd, 0, 0, 3000, "repeat: count exhausted");
        CHECK(ioctl(fd, EVIOCRMFF, fx.id) == 0);
    }

    close(fd);
    vi_destroy(ctx, pad);
    vi_disconnect(ctx);
    if (failures) return 1;
    printf("ff kernel timing ok\n");
    return 0;
}

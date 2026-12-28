/* SPDX-License-Identifier: MPL-2.0 */
/* P11 kernel differential consumer (test, shared by both paths).
 *
 * Runs a scripted FF_RUMBLE sequence against a device event node and logs
 * each action with a CLOCK_MONOTONIC timestamp.  The SAME binary is used for
 * the real-kernel path (no preload) and the libvirtualinput path (under
 * libvinput-preload.so, VINPUT_MODE=virtual VINPUT_ROLE=consumer).
 *
 * Two modes are supported:
 *   natural:  length=200 ms effect, NO explicit stop -> verifies the effect
 *             expires naturally after length (zero report without a consumer
 *             stop).  This detects an effect that keeps vibrating past length.
 *   explicit: length=5000 ms effect, explicit EV_FF stop after 300 ms -> verifies
 *             the effect stops when requested.  This detects an effect that
 *             ignores an explicit stop.
 *
 * The consumer operates ONLY on the specified single event node.  No fallback
 * to other event nodes is performed, so an existing physical controller is
 * never accidentally opened.
 *
 * All system calls are checked; short writes and ioctl failures abort with a
 * non-zero exit code so the orchestrating shell script never compares on a
 * failed consumer run.
 *
 * Output (stdout):
 *   MODE <natural|explicit> <ms>
 *   UPLOAD <id> <strong> <weak> <length> <delay> <ms>
 *   PLAY <id> <count> <ms>
 *   STOP_BEGIN <id> <ms>   (EV_FF stop write start)
 *   STOP_END <id> <ms>     (EV_FF stop write complete)
 *   RMFF_BEGIN <id> <ms>   (EVIOCRMFF ioctl start)
 *   RMFF_END <id> <ms>     (EVIOCRMFF ioctl complete)
 *   CLOSE <ms>             (fd close timestamp)
 *
 * argv[1] = event node path (e.g. /dev/input/event5 or /dev/input/event1000).
 * argv[2] = mode ("natural" or "explicit").
 */
#define _GNU_SOURCE
#include <linux/input.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>

static long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

static int upload(int fd, int strong, int weak, int length, int delay) {
    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.type = FF_RUMBLE;
    fx.id = -1;
    fx.u.rumble.strong_magnitude = (unsigned short)strong;
    fx.u.rumble.weak_magnitude = (unsigned short)weak;
    fx.replay.length = (unsigned short)length;
    fx.replay.delay = (unsigned short)delay;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) {
        fprintf(stderr, "EVIOCSFF: %s\n", strerror(errno));
        return -1;
    }
    printf("UPLOAD %d %d %d %d %d %ld\n", fx.id, strong, weak, length, delay, now_ms());
    fflush(stdout);
    return fx.id;
}

static int play(int fd, int id, int count) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = (uint16_t)id;
    ev.value = count;
    ssize_t n = write(fd, &ev, sizeof(ev));
    if (n < 0) {
        fprintf(stderr, "EV_FF play write: %s\n", strerror(errno));
        return -1;
    }
    if ((size_t)n != sizeof(ev)) {
        fprintf(stderr, "EV_FF play short write: %zd != %zu\n", n, sizeof(ev));
        return -1;
    }
    printf("PLAY %d %d %ld\n", id, count, now_ms());
    fflush(stdout);
    return 0;
}

static int stop(int fd, int id) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = (uint16_t)id;
    ev.value = 0;
    printf("STOP_BEGIN %d %ld\n", id, now_ms());
    fflush(stdout);
    ssize_t n = write(fd, &ev, sizeof(ev));
    if (n < 0) {
        fprintf(stderr, "EV_FF stop write: %s\n", strerror(errno));
        return -1;
    }
    if ((size_t)n != sizeof(ev)) {
        fprintf(stderr, "EV_FF stop short write: %zd != %zu\n", n, sizeof(ev));
        return -1;
    }
    printf("STOP_END %d %ld\n", id, now_ms());
    fflush(stdout);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: ff_consumer <event-node> <natural|explicit>\n");
        return 1;
    }
    const char *mode = argv[2];
    int natural = (strcmp(mode, "natural") == 0);
    int explicit_stop = (strcmp(mode, "explicit") == 0);
    if (!natural && !explicit_stop) {
        fprintf(stderr, "invalid mode: %s (use 'natural' or 'explicit')\n", mode);
        return 1;
    }

    /* Open ONLY the specified single event node.  No fallback to other nodes,
     * so an existing physical controller is never accidentally opened. */
    int fd = open(argv[1], O_RDWR);
    if (fd < 0) { perror("open"); return 1; }

    printf("MODE %s %ld\n", mode, now_ms());
    fflush(stdout);

    /* low-only: strong=40000, weak=0 (left actuator only). */
    int a = upload(fd, 40000, 0, natural ? 200 : 5000, 0);
    if (a < 0) { close(fd); return 1; }
    if (play(fd, a, 1) < 0) { close(fd); return 1; }
    if (natural) {
        /* Wait well beyond length=200 ms so the effect must expire naturally.
         * No explicit stop is issued in this mode. */
        usleep(400000);
    } else {
        usleep(300000);
        if (stop(fd, a) < 0) { close(fd); return 1; }
        /* Wait after explicit STOP before RMFF, so the comparator can observe
         * that vibration stopped due to STOP, not due to RMFF. */
        usleep(100000);
        printf("RMFF_BEGIN %d %ld\n", a, now_ms());
        fflush(stdout);
        if (ioctl(fd, EVIOCRMFF, a) < 0) {
            fprintf(stderr, "EVIOCRMFF: %s\n", strerror(errno));
            close(fd); return 1;
        }
        printf("RMFF_END %d %ld\n", a, now_ms());
        fflush(stdout);
    }

    /* high-only: strong=0, weak=40000 (right actuator only). */
    int b = upload(fd, 0, 40000, natural ? 200 : 5000, 0);
    if (b < 0) { close(fd); return 1; }
    if (play(fd, b, 1) < 0) { close(fd); return 1; }
    if (natural) {
        usleep(400000);
    } else {
        usleep(300000);
        if (stop(fd, b) < 0) { close(fd); return 1; }
        usleep(100000);
        printf("RMFF_BEGIN %d %ld\n", b, now_ms());
        fflush(stdout);
        if (ioctl(fd, EVIOCRMFF, b) < 0) {
            fprintf(stderr, "EVIOCRMFF: %s\n", strerror(errno));
            close(fd); return 1;
        }
        printf("RMFF_END %d %ld\n", b, now_ms());
        fflush(stdout);
    }

    /* Log CLOSE timestamp before closing, so the comparator can distinguish
     * natural expiration from close-induced stop. */
    printf("CLOSE %ld\n", now_ms());
    fflush(stdout);
    close(fd);
    return 0;
}

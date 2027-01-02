// SPDX-License-Identifier: MPL-2.0
// P13c FF_RUMBLE producer for the Sunshine E2E test.
//
// Plays scripted FF_RUMBLE sequences against a single virtual evdev node
// (opened through libvinput-preload.so, VINPUT_ROLE=consumer) and logs
// every action with a CLOCK_MONOTONIC timestamp, mirroring the P11
// ff_consumer conventions. It never falls back to another event node.
//
// Scenarios (argv[2]):
//   seq        left(40000/0) -> right(0/40000) -> both(40000/40000)
//              -> stop -> both again -> stop   (no stop between switches)
//   seq_rl     right(0/40000) -> left(40000/0) -> stop
//   single S W LEN_MS [sleep_ms]   one effect, no explicit stop
//   asym       strong=40000 weak=30000, explicit stop after 450 ms
//   gain       left 40000 effect, FF_GAIN 65535 -> 32768 while playing
//   erase      left effect erased (EVIOCRMFF) while playing
//   explicit_stop  play, STOP, observe zero, then ERASE
//   restart    play, STOP (observe zero), replay same effect, STOP
//   hang       play, then sleep until killed externally
//   close      left effect played, then fd closed abruptly (process exit)
//   multi NODE2  left on argv[1], right on NODE2, then stops
//
// Output lines (stdout, flushed):
//   PROD <scenario> <ms>
//   UPLOAD <id> <strong> <weak> <length> <ms>
//   PLAY <id> <count> <ms>
//   STOP <id> <ms>
//   ERASE <id> <ms>
//   GAIN <value> <ms>
//   CLOSE <ms>
#define _GNU_SOURCE
#include <linux/input.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>

static long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

static int upload(int fd, int strong, int weak, int length) {
    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.type = FF_RUMBLE;
    fx.id = -1;
    fx.u.rumble.strong_magnitude = (unsigned short)strong;
    fx.u.rumble.weak_magnitude = (unsigned short)weak;
    fx.replay.length = (unsigned short)length;
    fx.replay.delay = 0;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) {
        fprintf(stderr, "EVIOCSFF: %s\n", strerror(errno));
        return -1;
    }
    printf("UPLOAD %d %d %d %d %ld\n", fx.id, strong, weak, length, now_ms());
    fflush(stdout);
    return fx.id;
}

static int play(int fd, int id, int count) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = (uint16_t)id;
    ev.value = count;
    if (write(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) {
        fprintf(stderr, "EV_FF play: %s\n", strerror(errno));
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
    if (write(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) {
        fprintf(stderr, "EV_FF stop: %s\n", strerror(errno));
        return -1;
    }
    printf("STOP %d %ld\n", id, now_ms());
    fflush(stdout);
    return 0;
}

static int erase(int fd, int id) {
    if (ioctl(fd, EVIOCRMFF, id) < 0) {
        fprintf(stderr, "EVIOCRMFF: %s\n", strerror(errno));
        return -1;
    }
    printf("ERASE %d %ld\n", id, now_ms());
    fflush(stdout);
    return 0;
}

static int set_gain(int fd, int gain) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = FF_GAIN;
    ev.value = gain;
    if (write(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) {
        fprintf(stderr, "FF_GAIN write: %s\n", strerror(errno));
        return -1;
    }
    printf("GAIN %d %ld\n", gain, now_ms());
    fflush(stdout);
    return 0;
}

static void msleep(long ms) { usleep((useconds_t)ms * 1000); }

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: ff_producer <node> <scenario> [args...]\n");
        return 1;
    }
    const char *node = argv[1];
    const char *scen = argv[2];
    printf("PROD %s %ld\n", scen, now_ms());
    fflush(stdout);

    long pulse_hold = 0;
    int pulse_hold_given = 0;
    if (strcmp(scen, "pulse") == 0) {
        if (argc < 5 || argc > 6) {
            fprintf(stderr, "usage: ff_producer <node> pulse <S> <W> [hold_ms 500..3000]\n");
            return 1;
        }
        if (argc == 6) {
            char *end = NULL;
            errno = 0;
            long hold = strtol(argv[5], &end, 10);
            if (errno != 0 || *argv[5] == '\0' || *end != '\0' || hold < 500 || hold > 3000) {
                fprintf(stderr, "pulse hold_ms must be an integer 500..3000\n");
                return 1;
            }
            pulse_hold = hold;
            pulse_hold_given = 1;
        }
    }

    int fd = -1;
    for (int i = 0; i < 200; i++) {
        fd = open(node, O_RDWR);
        if (fd >= 0) break;
        usleep(50 * 1000);
    }
    if (fd < 0) { perror("open"); return 1; }
    int rc = 0;

    if (strcmp(scen, "seq") == 0 || strcmp(scen, "seq_rl") == 0) {
        // Overlapping plays: the second effect starts while the first is
        // still playing (no stop in between), so the kernel/vinputd FF
        // engine transitions without an intervening zero report. This is
        // the pattern that exposes the baseline Low/High collapse: the
        // second play produces the same low/high pair and Sunshine's
        // dedupe would swallow the transition.
        int first_strong = strcmp(scen, "seq") == 0 ? 40000 : 0;
        int first_weak = strcmp(scen, "seq") == 0 ? 0 : 40000;
        int a = upload(fd, first_strong, first_weak, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(500);
        int b = upload(fd, first_weak, first_strong, 20000);
        if (b < 0 || play(fd, b, 1) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0) rc = 1;
        msleep(500);
        if (play(fd, a, 1) < 0) rc = 1; /* restart after stop (T13) */
        msleep(450);
        if (stop(fd, b) < 0) rc = 1;
        msleep(450);
        if (stop(fd, a) < 0 || erase(fd, a) < 0) rc = 1;
    } else if (strcmp(scen, "pulse") == 0) {
        int a = upload(fd, atoi(argv[3]), atoi(argv[4]), 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        if (pulse_hold_given) {
            msleep(pulse_hold);
            if (stop(fd, a) < 0) rc = 1;
            msleep(900); /* observe the zero after STOP, before ERASE */
            if (erase(fd, a) < 0) rc = 1;
            msleep(300);
        } else {
            msleep(500);
            if (stop(fd, a) < 0 || erase(fd, a) < 0) rc = 1;
        }
    } else if (strcmp(scen, "single") == 0) {
        if (argc < 6) { fprintf(stderr, "single needs S W LEN SLEEP_MS\n"); return 1; }
        int s = atoi(argv[3]), w = atoi(argv[4]), len = atoi(argv[5]);
        int slp = argc > 6 ? atoi(argv[6]) : len + 900;
        int a = upload(fd, s, w, len);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(slp);
    } else if (strcmp(scen, "asym") == 0) {
        int a = upload(fd, 40000, 30000, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0) rc = 1;
    } else if (strcmp(scen, "gain") == 0) {
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(450);
        if (set_gain(fd, 32768) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0) rc = 1;
    } else if (strcmp(scen, "erase") == 0) {
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(450);
        if (erase(fd, a) < 0) rc = 1;
        msleep(400);
    } else if (strcmp(scen, "explicit_stop") == 0) {
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0) rc = 1;
        msleep(900); /* observe the zero after STOP, before ERASE/CLOSE */
        if (erase(fd, a) < 0) rc = 1;
        msleep(300);
    } else if (strcmp(scen, "restart") == 0) {
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0) rc = 1;
        msleep(700); /* full stop must be observed before replaying */
        if (play(fd, a, 1) < 0) rc = 1;
        msleep(500);
        if (stop(fd, a) < 0 || erase(fd, a) < 0) rc = 1;
        msleep(300);
    } else if (strcmp(scen, "hang") == 0) {
        /* Plays and then sleeps until killed externally (SIGKILL test). */
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(30000);
    } else if (strcmp(scen, "close") == 0) {
        int a = upload(fd, 40000, 0, 20000);
        if (a < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(450);
        printf("CLOSE %ld\n", now_ms());
        fflush(stdout);
        _exit(rc ? 1 : 0); /* abrupt: no stop, no erase, no cleanup */
    } else if (strcmp(scen, "multi") == 0) {
        if (argc < 4) { fprintf(stderr, "multi needs NODE2\n"); return 1; }
        int fd2 = open(argv[3], O_RDWR);
        if (fd2 < 0) { perror("open node2"); return 1; }
        int a = upload(fd, 40000, 0, 20000);
        int b = upload(fd2, 0, 40000, 20000);
        if (a < 0 || b < 0 || play(fd, a, 1) < 0) rc = 1;
        msleep(450);
        if (play(fd2, b, 1) < 0) rc = 1;
        msleep(450);
        if (stop(fd, a) < 0 || stop(fd2, b) < 0) rc = 1;
        close(fd2);
    } else {
        fprintf(stderr, "unknown scenario: %s\n", scen);
        return 1;
    }

    printf("CLOSE %ld\n", now_ms());
    fflush(stdout);
    close(fd);
    return rc;
}

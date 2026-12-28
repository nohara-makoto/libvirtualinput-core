// SPDX-License-Identifier: MPL-2.0
// P15a sync checker with two modes:
//   touch <touchpad-node> <creator.log>
//     Polls creator MARKs for the probe's extended touch sequence
//     (touch1 -> touch2 -> touch_partial -> touch_released) and dumps
//     EVIOCGKEY/ABS/MTSLOTS at each phase. A second client fd is opened
//     at the start and never reads until the end (ABS/MTSLOTS-only dumps,
//     so its queued events are not pruned by EVIOCGKEY); its final drain
//     must contain the queued doubletap transitions.
//   flood <gamepad-node> <creator.log>
//     Opens the node, does not read while the creator floods alternating
//     stick reports, then drains (expecting SYN_DROPPED) and dumps the
//     final state.
// Prints STATE lines in the same format as evdev_state_check.c.
// Exit nonzero on sync timeout or open failure.
#define _GNU_SOURCE
#include <linux/input.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <poll.h>

static long long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int open_retry(const char *node) {
    int fd = -1;
    for (int i = 0; i < 200 && fd < 0; i++) {
        fd = open(node, O_RDONLY | O_NONBLOCK);
        if (fd < 0) usleep(20000);
    }
    return fd;
}

static void dump_state2(const char *label, int fd, int with_key) {
    unsigned char keys[128] = {};
    long krc = 0; int kerrno = 0;
    if (with_key) {
        errno = 0;
        krc = ioctl(fd, EVIOCGKEY(sizeof(keys)), keys);
        kerrno = errno;
    }
    printf("STATE %s t=%lld keyrc=%ld keyerrno=%d keys=", label, mono_ms(), krc, kerrno);
    if (with_key) {
        int first = 1;
        for (int c = 0; c < 128 * 8; c++) {
            if (keys[c / 8] & (1 << (c % 8))) { printf("%s%d", first ? "" : ",", c); first = 0; }
        }
    } else {
        printf("SKIP");
    }
    printf(" abs=");
    int first = 1;
    int slotval = -99;
    for (int code = 0; code < 0x40; code++) {
        struct input_absinfo ai;
        errno = 0;
        long arc = ioctl(fd, EVIOCGABS(code), &ai);
        if (arc == 0 && (ai.maximum != 0 || ai.minimum != 0)) {
            printf("%s%d:%d", first ? "" : ",", code, ai.value);
            first = 0;
            if (code == ABS_MT_SLOT) slotval = ai.value;
        }
    }
    int slotvals[9];
    memset(slotvals, 0, sizeof(slotvals));
    slotvals[0] = ABS_MT_TRACKING_ID;
    slotvals[1] = -99; slotvals[2] = -99;
    errno = 0;
    long mrc = ioctl(fd, EVIOCGMTSLOTS(sizeof(slotvals)), slotvals);
    int merrno = errno;
    printf(" mtslots_rc=%ld mtslots_errno=%d mt=%d,%d slotabs=%d\n", mrc, merrno, slotvals[1], slotvals[2], slotval);
    fflush(stdout);
}

static int log_has(const char *path, const char *needle) {
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    char buf[512];
    int found = 0;
    while (fgets(buf, sizeof(buf), f)) {
        if (strstr(buf, needle)) { found = 1; break; }
    }
    fclose(f);
    return found;
}

static int wait_mark(const char *log, const char *mark, int tries) {
    char needle[128];
    snprintf(needle, sizeof(needle), "MARK %s ", mark);
    for (int i = 0; i < tries; i++) {
        if (log_has(log, needle)) return 1;
        usleep(20 * 1000);
    }
    return 0;
}

static int drain_count(int fd, int *saw_syn_dropped, int *saw_key_code, int *saw_key1, int *saw_key0) {
    /* Kernel evdev buffers all queued events in the client ring, but the
     * preload path delivers asynchronously (broker writer thread into a
     * socketpair), so poll until the stream is quiet instead of stopping
     * at the first EAGAIN. */
    struct input_event ev[128];
    int total = 0;
    int quiet = 0;
    for (int iter = 0; iter < 200 && quiet < 10; iter++) {
        struct pollfd pfd = {.fd = fd, .events = POLLIN};
        int pr = poll(&pfd, 1, 100);
        if (pr <= 0) { quiet++; continue; }
        quiet = 0;
        ssize_t n = read(fd, ev, sizeof(ev));
        if (n <= 0) { quiet++; continue; }
        for (int i = 0; i < (int)(n / (ssize_t)sizeof(struct input_event)); i++) {
            total++;
            if (saw_syn_dropped && ev[i].type == EV_SYN && ev[i].code == SYN_DROPPED) *saw_syn_dropped += 1;
            if (saw_key_code && ev[i].type == EV_KEY && ev[i].code == *saw_key_code) {
                if (ev[i].value == 1 && saw_key1) *saw_key1 = 1;
                if (ev[i].value == 0 && saw_key0) *saw_key0 = 1;
            }
        }
    }
    return total;
}

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: evdev_sync_check <touch|flood> <node> <creator.log>\n"); return 1; }
    const char *mode = argv[1];
    const char *node = argv[2];
    const char *log = argv[3];
    int fd = open_retry(node);
    if (fd < 0) { printf("STATE open-failed errno=%d\n", errno); return 1; }
    if (strcmp(mode, "touch") == 0) {
        int fd2 = open_retry(node);
        if (fd2 < 0) { printf("STATE client2-open-failed errno=%d\n", errno); return 1; }
        dump_state2("initial", fd, 1);
        struct { const char *mark; const char *phase; } seq[] = {
            {"touch1", "touch1"}, {"touch2", "touch2"},
            {"touch_partial", "partial"}, {"touch_released", "released"},
        };
        for (size_t i = 0; i < sizeof(seq) / sizeof(seq[0]); i++) {
            if (!wait_mark(log, seq[i].mark, 1500)) {
                printf("STATE sync-timeout waiting %s\n", seq[i].mark);
                return 2;
            }
            usleep(300 * 1000);
            dump_state2(seq[i].phase, fd, 1);
            char c2label[64];
            snprintf(c2label, sizeof(c2label), "c2-%s", seq[i].phase);
            dump_state2(c2label, fd2, 0);
            if (strcmp(seq[i].phase, "touch2") == 0) {
                int fd3 = open_retry(node);
                if (fd3 >= 0) {
                    dump_state2("fresh-touch2", fd3, 1);
                    close(fd3);
                } else {
                    printf("STATE fresh-open-failed errno=%d\n", errno);
                    return 2;
                }
            }
        }
        int code = 333; /* BTN_TOOL_DOUBLETAP */
        int sd = 0, s1 = 0, s0 = 0;
        int total = drain_count(fd2, &sd, &code, &s1, &s0);
        printf("CLIENT2DRAIN count=%d doubletap_down=%d doubletap_up=%d syn_dropped=%d\n", total, s1, s0, sd);
        fflush(stdout);
        close(fd2);
        close(fd);
        return 0;
    }
    if (strcmp(mode, "flood") == 0) {
        dump_state2("initial", fd, 1);
        /* Do not read while the creator floods; wait for flood-done. */
        if (!wait_mark(log, "flood-done", 2500)) {
            printf("STATE sync-timeout waiting flood-done\n");
            return 2;
        }
        usleep(800 * 1000);
        int sd = 0;
        int total = drain_count(fd, &sd, NULL, NULL, NULL);
        printf("FLOOD drained=%d syn_dropped=%d\n", total, sd);
        fflush(stdout);
        dump_state2("final-flood", fd, 1);
        close(fd);
        return 0;
    }
    fprintf(stderr, "unknown mode %s\n", mode);
    return 1;
}

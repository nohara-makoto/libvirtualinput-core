// SPDX-License-Identifier: MPL-2.0
// P15/P15a evdev state-query checker: queries EVIOCGKEY/EVIOCGABS/
// EVIOCGMTSLOTS (plus static EVIOCGNAME/ID/BIT/PROP/UNIQ) at several
// phases and prints comparable STATE/STATIC lines with per-ioctl
// return code and errno. Usage: evdev_state_check <node> <go> <go2> <creator.log>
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

static long long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int open_retry(const char *node) {
    int fd = -1;
    for (int i = 0; i < 100 && fd < 0; i++) {
        fd = open(node, O_RDONLY | O_NONBLOCK);
        if (fd < 0) usleep(20000);
    }
    return fd;
}

static void dump_static(const char *label, int fd) {
    char name[256] = "";
    struct input_id id;
    unsigned char bits[128] = {};
    unsigned char props[16] = {};
    char uniq[256] = "";
    errno = 0; long nrc = ioctl(fd, EVIOCGNAME(sizeof(name)), name); int nerrno = errno;
    errno = 0; long irc = ioctl(fd, EVIOCGID, &id); int ierrno = errno;
    errno = 0; long brc = ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(bits)), bits); int berrno = errno;
    errno = 0; long prc = ioctl(fd, EVIOCGPROP(sizeof(props)), props); int perrno = errno;
    errno = 0; long urc = ioctl(fd, EVIOCGUNIQ(sizeof(uniq)), uniq); int uerrno = errno;
    printf("STATIC %s name_rc=%ld name_errno=%d id_rc=%ld id_errno=%d bit_rc=%ld bit_errno=%d prop_rc=%ld prop_errno=%d uniq_rc=%ld uniq_errno=%d\n",
           label, nrc, nerrno, irc, ierrno, brc, berrno, prc, perrno, urc, uerrno);
    fflush(stdout);
    (void)name; (void)id; (void)bits; (void)props; (void)uniq;
}

static void dump_state(const char *label, int fd) {
    unsigned char keys[128] = {};
    errno = 0;
    long krc = ioctl(fd, EVIOCGKEY(sizeof(keys)), keys);
    int kerrno = errno;
    printf("STATE %s t=%lld keyrc=%ld keyerrno=%d keys=", label, mono_ms(), krc, kerrno);
    int first = 1;
    for (int c = 0; c < 128 * 8; c++) {
        if (keys[c / 8] & (1 << (c % 8))) { printf("%s%d", first ? "" : ",", c); first = 0; }
    }
    printf(" abs=");
    first = 1;
    for (int code = 0; code < 0x40; code++) {
        struct input_absinfo ai;
        errno = 0;
        long arc = ioctl(fd, EVIOCGABS(code), &ai);
        if (arc == 0 && (ai.maximum != 0 || ai.minimum != 0)) {
            printf("%s%d:%d", first ? "" : ",", code, ai.value);
            first = 0;
        }
    }
    int slotvals[9];
    memset(slotvals, 0, sizeof(slotvals));
    slotvals[0] = ABS_MT_TRACKING_ID;
    slotvals[1] = -99; slotvals[2] = -99;
    errno = 0;
    long mrc = ioctl(fd, EVIOCGMTSLOTS(sizeof(slotvals)), slotvals);
    int merrno = errno;
    printf(" mtslots_rc=%ld mtslots_errno=%d mt=%d,%d\n", mrc, merrno, slotvals[1], slotvals[2]);
    fflush(stdout);
}

static int drain(int fd, const char *label) {
    struct input_event ev[64];
    int total = 0;
    for (;;) {
        ssize_t n = read(fd, ev, sizeof(ev));
        if (n <= 0) break;
        total += (int)(n / (ssize_t)sizeof(struct input_event));
    }
    printf("DRAIN %s t=%lld count=%d\n", label, mono_ms(), total);
    fflush(stdout);
    return total;
}

static void touch_file(const char *path) {
    int gf = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (gf >= 0) close(gf);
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

static int wait_log(const char *path, const char *needle, int tries) {
    for (int i = 0; i < tries; i++) {
        if (log_has(path, needle)) return 1;
        usleep(20 * 1000);
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: evdev_state_check <node> <go> <go2> [creator.log]\n"); return 1; }
    const char *node = argv[1];
    const char *gofile = argv[2];
    const char *go2file = argv[3];
    const char *creator_log = argc > 4 ? argv[4] : NULL;
    int fd = open_retry(node);
    if (fd < 0) { printf("STATE open-failed errno=%d\n", errno); return 1; }
    dump_state("initial", fd);
    dump_static("initial", fd);
    touch_file(gofile);
    if (creator_log) {
        /* MARK is flushed before set_state; SET_STATE1 is only printed
         * after the creator's go2 wait, so synchronizing on MARK (plus a
         * settle delay) is the race-free signal for "state1 submitted". */
        if (!wait_log(creator_log, "MARK state1-buttons-sticks-trigger", 1500)) {
            printf("STATE sync-timeout waiting MARK state1\n");
            return 2;
        }
        usleep(300 * 1000);
    } else {
        usleep(1200 * 1000);
    }
    dump_state("unread", fd);
    if (go2file) touch_file(go2file);
    drain(fd, "after-unread");
    dump_state("after-drain", fd);
    int fd2 = open_retry(node);
    if (fd2 >= 0) {
        dump_state("fresh-open", fd2);
        close(fd2);
    } else {
        printf("STATE fresh-open-failed errno=%d\n", errno);
        return 2;
    }
    int dfd = dup(fd);
    if (dfd >= 0) {
        dump_state("dup", dfd);
        close(dfd);
    }
    usleep(1500 * 1000);
    dump_state("later", fd);
    drain(fd, "final");
    dump_state("final", fd);
    if (creator_log) {
        if (!wait_log(creator_log, "MARK done", 750)) {
            printf("STATE sync-timeout waiting MARK done\n");
            return 2;
        }
        /* Wait until the device node actually disappears (creator exit
         * lags the MARK done line by a few hundred ms), then dump. */
        for (int i = 0; i < 250; i++) {
            if (access(node, F_OK) < 0) break;
            usleep(20 * 1000);
        }
        usleep(200 * 1000);
        dump_state("after-delete", fd);
        dump_static("after-delete", fd);
    }
    close(fd);
    return 0;
}

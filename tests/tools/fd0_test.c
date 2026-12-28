/* SPDX-License-Identifier: MPL-2.0 */
/* P9 Stage2: FD 0 protection + multi-handle isolation + joydev ownership.
 *
 * A virtual evdev/joydev open/close must NOT close an unrelated FD (the
 * evdev/joydev vfd had token_fd=0 from calloc, and vfd_release closed it).
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static char tgt0[256];

static int check0(const char *tag) {
    if (fcntl(0, F_GETFD) < 0) {
        printf("%s: FD0 closed (%s)\n", tag, strerror(errno));
        return 1;
    }
    char p[64], t[256] = {0};
    snprintf(p, sizeof(p), "/proc/self/fd/0");
    ssize_t n = readlink(p, t, sizeof(t) - 1);
    if (n > 0) t[n] = '\0';
    if (strcmp(t, tgt0) != 0) {
        printf("%s: FD0 changed %s -> %s\n", tag, tgt0, t);
        return 1;
    }
    return 0;
}

static int open_close(const char *path) {
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return -1;
    close(fd);
    return 0;
}

int main(void) {
    int k = open("/etc/hostname", O_RDONLY);
    if (k < 0) { perror("open /etc/hostname"); return 1; }
    if (dup2(k, 0) < 0) { perror("dup2"); return 1; }
    if (k > 0) close(k); /* do not close FD 0 if it was the open target */
    char p[64];
    snprintf(p, sizeof(p), "/proc/self/fd/0");
    ssize_t n = readlink(p, tgt0, sizeof(tgt0) - 1);
    if (n > 0) tgt0[n] = '\0';

    int fail = 0;
    fail |= check0("before");

    /* T1: evdev open/close must not touch FD 0. */
    for (int i = 0; i < 200; i++) {
        if (open_close("/dev/input/event1000") < 0) { printf("open evdev fail\n"); return 1; }
        fail |= check0("evdev");
    }
    /* joydev ownership. */
    for (int i = 0; i < 200; i++) {
        if (open_close("/dev/input/js1000") < 0) { printf("open joydev fail\n"); return 1; }
        fail |= check0("joydev");
    }
    /* T2: multi-handle isolation — keep A open while B opens/closes. */
    int a = open("/dev/input/event1000", O_RDONLY | O_NONBLOCK);
    if (a < 0) { printf("open A fail\n"); return 1; }
    for (int i = 0; i < 200; i++) {
        if (open_close("/dev/input/event1000") < 0) { printf("open B fail\n"); return 1; }
        if (fcntl(a, F_GETFD) < 0) { printf("handle A closed by B at %d\n", i); fail = 1; break; }
        fail |= check0("multi");
    }
    close(a);
    fail |= check0("after A close");

    if (fail) { printf("fd0 FAIL\n"); return 1; }
    printf("fd0 ok\n");
    return 0;
}
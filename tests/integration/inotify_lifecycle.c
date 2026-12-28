/* SPDX-License-Identifier: MPL-2.0 */
/* P8-1: inotify lifecycle — rm_watch must NOT close the public FD, and
 * VINPUT_MODE=off/unset must delegate to the real inotify (no virtual pipe).
 *
 * Exit 0 on success, 1 on failure. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

static int fails;
#define CHECK(c) do { if (!(c)) { \
    fprintf(stderr, "FAIL %d: %s (errno=%s)\n", __LINE__, #c, strerror(errno)); \
    fails++; } } while (0)

static int is_real_inotify(int fd) {
    char p[64], t[256];
    snprintf(p, sizeof(p), "/proc/self/fd/%d", fd);
    ssize_t n = readlink(p, t, sizeof(t) - 1);
    if (n <= 0) return 0;
    t[n] = '\0';
    return strstr(t, "inotify") != NULL;
}

int main(void) {
    const char *mode = getenv("VINPUT_MODE");
    int expect_virtual = mode && strcmp(mode, "virtual") == 0;

    int fd = inotify_init1(0);
    CHECK(fd >= 0);
    if (fd < 0) return 1;

    /* OFF / unset must be a real inotify; virtual must be the pipe. */
    if (expect_virtual) {
        CHECK(!is_real_inotify(fd));
    } else {
        CHECK(is_real_inotify(fd));
    }

    /* Real watch (e.g. /tmp).  Its wd is >= 1. */
    int w1 = inotify_add_watch(fd, "/tmp", IN_ALL_EVENTS);
    CHECK(w1 >= 1);

    /* Virtual watch on /dev/input (only meaningful under virtual+broker). */
    int w2 = inotify_add_watch(fd, "/dev/input", IN_ALL_EVENTS);

    /* Removing the real watch must NOT close the public FD. */
    int r1 = inotify_rm_watch(fd, w1);
    CHECK(r1 == 0);
    CHECK(fcntl(fd, F_GETFD) >= 0);

    /* Removing the virtual watch (if any) must NOT close the public FD. */
    if (w2 >= 0) {
        int r2 = inotify_rm_watch(fd, w2);
        CHECK(r2 == 0);
        CHECK(fcntl(fd, F_GETFD) >= 0);
    }

    /* Re-register after removal. */
    int w3 = inotify_add_watch(fd, "/tmp", IN_ALL_EVENTS);
    CHECK(w3 >= 1);
    CHECK(fcntl(fd, F_GETFD) >= 0);
    (void)w3;

    /* Closing the (still valid) FD must succeed exactly once. */
    CHECK(close(fd) == 0);

    if (fails) { fprintf(stderr, "FAIL inotify lifecycle (%d)\n", fails); return 1; }
    printf("inotify lifecycle ok\n");
    return 0;
}
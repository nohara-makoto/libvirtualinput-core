/* SPDX-License-Identifier: MPL-2.0 */
/* P9 Stage2: udev_monitor ref/unref semantics and FD lifecycle.
 *
 * Verifies that monitor ref()/unref() follow libudev semantics for BOTH the
 * real monitor (OFF / unset / unknown VINPUT_MODE) and the virtual monitor:
 *   - ref() returns the same object and keeps the monitor (and its FD) valid
 *   - the final unref() releases the monitor and its FD
 *   - 1000 create/ref/unref cycles do not leak file descriptors
 */
#define _GNU_SOURCE
#include <libudev.h>

#include <dirent.h>
#include <stdio.h>

static int fd_count(void) {
    DIR *d = opendir("/proc/self/fd");
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL)
        if (e->d_name[0] != '.') n++;
    closedir(d);
    return n;
}

int main(void) {
    int base = fd_count();
    if (base < 0) { fprintf(stderr, "fd_count failed\n"); return 1; }

    for (int i = 0; i < 1000; i++) {
        struct udev *u = udev_new();
        if (!u) { fprintf(stderr, "udev_new failed at %d\n", i); return 1; }

        struct udev_monitor *m = udev_monitor_new_from_netlink(u, "udev");
        if (!m) { fprintf(stderr, "monitor_new failed at %d\n", i); return 1; }

        udev_monitor_filter_add_match_subsystem_devtype(m, "input", NULL);
        /* get_fd before enable_receiving must still expose a valid FD. */
        if (udev_monitor_get_fd(m) < 0) {
            fprintf(stderr, "get_fd before enable invalid at %d\n", i);
            return 1;
        }
        /* enable_receiving is idempotent: a second call must not leak FDs. */
        if (udev_monitor_enable_receiving(m) != 0) {
            fprintf(stderr, "enable_receiving failed at %d\n", i);
            return 1;
        }
        if (udev_monitor_enable_receiving(m) != 0) {
            fprintf(stderr, "second enable_receiving failed at %d\n", i);
            return 1;
        }
        if (udev_monitor_get_fd(m) < 0) {
            fprintf(stderr, "get_fd invalid at %d\n", i);
            return 1;
        }

        /* ref() must return the same object; one extra reference is held. */
        struct udev_monitor *m2 = udev_monitor_ref(m);
        if (m2 != m) {
            fprintf(stderr, "ref returned different pointer at %d\n", i);
            return 1;
        }
        udev_monitor_unref(m); /* 2 -> 1: still alive, FD still valid */
        if (udev_monitor_get_fd(m) < 0) {
            fprintf(stderr, "FD invalid while a reference is held at %d\n", i);
            return 1;
        }
        udev_monitor_unref(m); /* 1 -> 0: released */
        udev_unref(u);
    }

    int end = fd_count();
    printf("fds %d -> %d\n", base, end);
    if (end > base + 5) {
        fprintf(stderr, "monitor FD leak\n");
        return 1;
    }
    printf("monitor ref ok\n");
    return 0;
}
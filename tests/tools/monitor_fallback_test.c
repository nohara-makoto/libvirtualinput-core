/* SPDX-License-Identifier: MPL-2.0 */
/* P9: broker-disconnect monitor fallback.
 *
 * Creates a virtual monitor, enables it, then (after the broker is killed by
 * the test) calls receive_device().  The shim must fall back to the real
 * netlink monitor without crashing, and get_fd() must stay valid.
 */
#define _GNU_SOURCE
#include <libudev.h>

#include <stdio.h>
#include <unistd.h>

int main(void) {
    struct udev *u = udev_new();
    if (!u) { fprintf(stderr, "udev_new failed\n"); return 1; }
    struct udev_monitor *m = udev_monitor_new_from_netlink(u, "udev");
    if (!m) { fprintf(stderr, "monitor_new failed\n"); return 1; }
    udev_monitor_filter_add_match_subsystem_devtype(m, "input", NULL);
    if (udev_monitor_enable_receiving(m) != 0) { fprintf(stderr, "enable failed\n"); return 1; }
    printf("ready fd=%d\n", udev_monitor_get_fd(m));
    fflush(stdout);

    sleep(2); /* test kills the broker during this window */

    /* Must not crash; falls back to the real monitor. */
    struct udev_device *d = udev_monitor_receive_device(m);
    if (d) udev_device_unref(d);
    int fd = udev_monitor_get_fd(m);
    printf("after_disconnect fd=%d\n", fd);
    udev_monitor_unref(m);
    udev_unref(u);
    if (fd < 0) { fprintf(stderr, "fd invalid after disconnect\n"); return 1; }
    printf("fallback ok\n");
    return 0;
}
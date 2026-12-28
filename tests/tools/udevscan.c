/* SPDX-License-Identifier: MPL-2.0 */
/* P2: libudev enumeration / monitor smoke. */
#include <libudev.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    int real_only = argc > 1 && strcmp(argv[1], "real") == 0;
    struct udev *u = udev_new();
    if (!u) {
        fprintf(stderr, "udev_new failed\n");
        return 1;
    }

    struct udev_enumerate *e = udev_enumerate_new(u);
    udev_enumerate_add_match_subsystem(e, "input");
    if (udev_enumerate_scan_devices(e) != 0) {
        fprintf(stderr, "scan failed\n");
        return 1;
    }
    int virtual_count = 0;
    struct udev_list_entry *entry;
    udev_list_entry_foreach(entry, udev_enumerate_get_list_entry(e)) {
        const char *name = udev_list_entry_get_name(entry);
        const char *syspath = udev_list_entry_get_value(entry);
        struct udev_device *d = udev_device_new_from_syspath(u, syspath);
        if (!d) continue;
        const char *node = udev_device_get_devnode(d);
        const char *input = udev_device_get_property_value(d, "ID_INPUT_JOYSTICK");
        if (node && strstr(node, "event1") && input && strcmp(input, "1") == 0) {
            printf("virtual %s node=%s sysname=%s devnum=%u:%u\n", name, node,
                   udev_device_get_sysname(d), major(udev_device_get_devnum(d)),
                   minor(udev_device_get_devnum(d)));
            virtual_count++;
        }
        udev_device_unref(d);
    }
    udev_enumerate_unref(e);

    struct udev_monitor *m = udev_monitor_new_from_netlink(u, "udev");
    udev_monitor_filter_add_match_subsystem_devtype(m, "input", NULL);
    udev_monitor_enable_receiving(m);
    int fd = udev_monitor_get_fd(m);
    printf("monitor_fd=%d\n", fd);
    udev_monitor_unref(m);
    udev_unref(u);

    if (!real_only && virtual_count == 0) {
        fprintf(stderr, "no virtual input device enumerated\n");
        return 1;
    }
    printf("udevscan ok\n");
    return 0;
}
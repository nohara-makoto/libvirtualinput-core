/* SPDX-License-Identifier: MPL-2.0 */
/* P9: detailed udev input-device dump (classification diagnostics).
 *
 * For every "input" device prints syspath, sysname, devnode, major/minor,
 * subsystem, devtype and all ID_INPUT_* / ID_VENDOR_ID / ID_MODEL_ID
 * properties, plus the monitor FD.  Works against the real libudev or the
 * libvinput udev shim (VINPUT_MODE=virtual).
 */
#define _GNU_SOURCE
#include <libudev.h>

#include <stdio.h>
#include <string.h>
#include <sys/sysmacros.h>

static const char *prop_or(struct udev_device *d, const char *k) {
    const char *v = udev_device_get_property_value(d, k);
    return v ? v : "-";
}

int main(void) {
    struct udev *u = udev_new();
    if (!u) { fprintf(stderr, "udev_new failed\n"); return 1; }

    struct udev_enumerate *e = udev_enumerate_new(u);
    udev_enumerate_add_match_subsystem(e, "input");
    if (udev_enumerate_scan_devices(e) != 0) {
        fprintf(stderr, "scan failed\n");
        return 1;
    }

    struct udev_list_entry *entry;
    int count = 0;
    udev_list_entry_foreach(entry, udev_enumerate_get_list_entry(e)) {
        const char *syspath = udev_list_entry_get_name(entry);
        struct udev_device *d = udev_device_new_from_syspath(u, syspath);
        if (!d) continue;
        const char *node = udev_device_get_devnode(d);
        dev_t dn = udev_device_get_devnum(d);
        printf("device %s\n", syspath);
        printf("  sysname=%s devnode=%s\n", udev_device_get_sysname(d), node ? node : "-");
        printf("  major=%u minor=%u subsystem=%s devtype=%s\n", major(dn), minor(dn),
               udev_device_get_subsystem(d) ? udev_device_get_subsystem(d) : "-",
               udev_device_get_devtype(d) ? udev_device_get_devtype(d) : "-");
        printf("  ID_INPUT=%s ID_INPUT_JOYSTICK=%s ID_INPUT_KEYBOARD=%s ID_INPUT_KEY=%s\n",
               prop_or(d, "ID_INPUT"), prop_or(d, "ID_INPUT_JOYSTICK"),
               prop_or(d, "ID_INPUT_KEYBOARD"), prop_or(d, "ID_INPUT_KEY"));
        printf("  ID_INPUT_MOUSE=%s ID_INPUT_TOUCHSCREEN=%s ID_INPUT_TOUCHPAD=%s "
               "ID_INPUT_TABLET=%s ID_INPUT_ACCELEROMETER=%s\n",
               prop_or(d, "ID_INPUT_MOUSE"), prop_or(d, "ID_INPUT_TOUCHSCREEN"),
               prop_or(d, "ID_INPUT_TOUCHPAD"), prop_or(d, "ID_INPUT_TABLET"),
               prop_or(d, "ID_INPUT_ACCELEROMETER"));
        printf("  ID_VENDOR_ID=%s ID_MODEL_ID=%s\n", prop_or(d, "ID_VENDOR_ID"),
               prop_or(d, "ID_MODEL_ID"));
        udev_device_unref(d);
        count++;
    }
    udev_enumerate_unref(e);

    struct udev_monitor *m = udev_monitor_new_from_netlink(u, "udev");
    udev_monitor_filter_add_match_subsystem_devtype(m, "input", NULL);
    udev_monitor_enable_receiving(m);
    printf("devices=%d monitor_fd=%d\n", count, udev_monitor_get_fd(m));
    udev_monitor_unref(m);
    udev_unref(u);
    return 0;
}
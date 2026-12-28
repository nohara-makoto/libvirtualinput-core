// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// P5 stage-2 producer using the *standard Linux uinput API* (no libvirtualinput
// C ABI).  With VINPUT_PERSIST=1 the preload attaches the created device to the
// matching persistent logical device instead of creating a dynamic one.
//
//   uinput_persist_producer <kind> <action>
//     kind:   keyboard | mouse-rel | mouse-abs
//     action: create                 create + hold briefly + destroy
//             press:<code>:<hold_ms>  create + press <code> + hold + destroy
//             crash:<code>:<hold_ms>  create + press <code> + hold + _exit (no destroy)
//             badcap                  create with mismatched capabilities (attach must fail)
//
// Exit: 0 on success, 1 on setup/create/write failure.

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int setup_keyboard(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_KEYBIT, KEY_A);
    ioctl(fd, UI_SET_KEYBIT, KEY_B);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Sunshine Virtual Keyboard");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1234;
    s.id.product = 0x5678;
    s.id.version = 1;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

// Full canonical keyboard range (KEY_RANGES 1..766), as advertised by real
// libvirtualhid/Sunshine keyboards.  The range includes the gamepad button
// codes (0x100..0x10f, 0x120..0x13f), so capability-based classification must
// still treat this as a keyboard (it has letter keys < 256 and no gamepad ABS).
static int setup_keyboard_full(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    for (int k = 1; k <= 766; k++) ioctl(fd, UI_SET_KEYBIT, k);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Sunshine Virtual Keyboard");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1209;
    s.id.product = 0x0002;
    s.id.version = 1;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

static int setup_mouse_rel(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_REL);
    ioctl(fd, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(fd, UI_SET_RELBIT, REL_X);
    ioctl(fd, UI_SET_RELBIT, REL_Y);
    ioctl(fd, UI_SET_RELBIT, REL_WHEEL);
    ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_POINTER);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Sunshine Virtual Mouse");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1234;
    s.id.product = 0x5679;
    s.id.version = 1;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

static int setup_mouse_abs(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    ioctl(fd, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT);
    struct uinput_abs_setup ax;
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_X;
    ax.absinfo.minimum = 0;
    ax.absinfo.maximum = 65535;
    ioctl(fd, UI_ABS_SETUP, &ax);
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_Y;
    ax.absinfo.minimum = 0;
    ax.absinfo.maximum = 65535;
    ioctl(fd, UI_ABS_SETUP, &ax);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Sunshine Virtual Absolute Mouse");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1234;
    s.id.product = 0x567a;
    s.id.version = 1;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

// Standard gamepad: gamepad buttons + gamepad ABS axes + EV_FF.  Must stay
// dynamic even with VINPUT_PERSIST=1 (never misclassified as an abs mouse).
static int setup_gamepad(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    ioctl(fd, UI_SET_EVBIT, EV_FF);
    ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH);
    ioctl(fd, UI_SET_KEYBIT, BTN_EAST);
    ioctl(fd, UI_SET_ABSBIT, ABS_X);
    ioctl(fd, UI_SET_ABSBIT, ABS_Y);
    ioctl(fd, UI_SET_ABSBIT, ABS_RX);
    ioctl(fd, UI_SET_ABSBIT, ABS_RY);
    ioctl(fd, UI_SET_FFBIT, FF_RUMBLE);
    struct uinput_abs_setup ax;
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_X; ax.absinfo.minimum = -32768; ax.absinfo.maximum = 32767;
    ioctl(fd, UI_ABS_SETUP, &ax);
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_Y; ax.absinfo.minimum = -32768; ax.absinfo.maximum = 32767;
    ioctl(fd, UI_ABS_SETUP, &ax);
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_RX; ax.absinfo.minimum = -32768; ax.absinfo.maximum = 32767;
    ioctl(fd, UI_ABS_SETUP, &ax);
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_RY; ax.absinfo.minimum = -32768; ax.absinfo.maximum = 32767;
    ioctl(fd, UI_ABS_SETUP, &ax);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Sunshine Virtual Gamepad");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1234;
    s.id.product = 0x5700;
    s.id.version = 1;
    s.ff_effects_max = 16;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

// Deliberately mismatched capabilities: detected as an absolute mouse but with
// an ABS_X range that does not match the canonical profile (attach must fail).
static int setup_badcap(int fd) {
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    struct uinput_abs_setup ax;
    memset(&ax, 0, sizeof(ax));
    ax.code = ABS_X;
    ax.absinfo.minimum = 0;
    ax.absinfo.maximum = 100; /* canonical is 0..65535 -> mismatch */
    ioctl(fd, UI_ABS_SETUP, &ax);
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    snprintf(s.name, sizeof(s.name), "Mismatched Device");
    s.id.bustype = BUS_USB;
    s.id.vendor = 0x1234;
    s.id.product = 0x5678;
    s.id.version = 1;
    return ioctl(fd, UI_DEV_SETUP, &s);
}

static void emit(int fd, int type, int code, int value) {
    struct input_event e;
    memset(&e, 0, sizeof(e));
    e.type = type;
    e.code = code;
    e.value = value;
    if (write(fd, &e, sizeof(e)) != (ssize_t)sizeof(e)) {
        fprintf(stderr, "write: %s\n", strerror(errno));
        exit(1);
    }
}

static void syn(int fd) { emit(fd, EV_SYN, SYN_REPORT, 0); }

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 3) {
        fprintf(stderr, "usage: %s <kind> <action>\n", argv[0]);
        return 1;
    }
    const char *kind = argv[1];
    const char *action = argv[2];

    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "open /dev/uinput: %s\n", strerror(errno));
        return 1;
    }
    int rc;
    if (strcmp(kind, "keyboard") == 0) rc = setup_keyboard(fd);
    else if (strcmp(kind, "keyboard-full") == 0) rc = setup_keyboard_full(fd);
    else if (strcmp(kind, "mouse-rel") == 0) rc = setup_mouse_rel(fd);
    else if (strcmp(kind, "mouse-abs") == 0) rc = setup_mouse_abs(fd);
    else if (strcmp(kind, "gamepad") == 0) rc = setup_gamepad(fd);
    else if (strcmp(kind, "badcap") == 0) rc = setup_badcap(fd);
    else { fprintf(stderr, "unknown kind %s\n", kind); return 1; }
    if (rc != 0) {
        fprintf(stderr, "setup: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    if (ioctl(fd, UI_DEV_CREATE) != 0) {
        fprintf(stderr, "UI_DEV_CREATE: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("created\n");

    /* Create, wait for a trigger file, then write.  Lets a consumer open the
     * (dynamic) device before the event is emitted. */
    if (strncmp(action, "waitwrite:", 10) == 0) {
        const char *c1 = strchr(action, ':');
        const char *c2 = strchr(c1 + 1, ':');
        int code = atoi(c1 + 1);
        const char *trig = c2 ? c2 + 1 : "";
        for (int i = 0; i < 200; i++) {
            if (trig[0] && access(trig, F_OK) == 0) break;
            usleep(50 * 1000);
        }
        emit(fd, EV_KEY, code, 1);
        syn(fd);
        usleep(300 * 1000);
        ioctl(fd, UI_DEV_DESTROY);
        close(fd);
        printf("done\n");
        return 0;
    }

    /* Recreate on the same FD: create keyboard, destroy, then create a
     * relative mouse.  Verifies builder + persistent state is reset. */
    if (strcmp(action, "recreate") == 0) {
        ioctl(fd, UI_DEV_DESTROY);
        int rc2 = setup_mouse_rel(fd);
        if (rc2 != 0 || ioctl(fd, UI_DEV_CREATE) != 0) {
            fprintf(stderr, "recreate create: %s\n", strerror(errno));
            close(fd);
            return 1;
        }
        emit(fd, EV_REL, REL_X, 25);
        syn(fd);
        usleep(100 * 1000);
        ioctl(fd, UI_DEV_DESTROY);
        close(fd);
        printf("done\n");
        return 0;
    }

    if (strncmp(action, "press:", 6) == 0 || strncmp(action, "crash:", 6) == 0) {
        int crash = strncmp(action, "crash:", 6) == 0;
        const char *c1 = strchr(action, ':');
        const char *c2 = strchr(c1 + 1, ':');
        int code = atoi(c1 + 1);
        int hold = c2 ? atoi(c2 + 1) : 300;
        if (strcmp(kind, "keyboard") == 0 || strcmp(kind, "keyboard-full") == 0) { emit(fd, EV_KEY, code, 1); syn(fd); }
        else if (strcmp(kind, "mouse-rel") == 0) {
            if (code == 272) { emit(fd, EV_KEY, BTN_LEFT, 1); syn(fd); }
            else { emit(fd, EV_REL, REL_X, 25); syn(fd); }
        } else if (strcmp(kind, "mouse-abs") == 0) {
            if (code == 272) { emit(fd, EV_KEY, BTN_LEFT, 1); syn(fd); }
            else { emit(fd, EV_ABS, ABS_X, 960); syn(fd); }
        } else if (strcmp(kind, "gamepad") == 0) {
            emit(fd, EV_KEY, code, 1); syn(fd);
        }
        usleep((useconds_t)hold * 1000);
        if (crash) {
            /* Abnormal exit: no UI_DEV_DESTROY, no close. */
            _exit(0);
        }
        ioctl(fd, UI_DEV_DESTROY);
        close(fd);
        printf("done\n");
        return 0;
    }

    /* create / badcap: hold briefly then destroy */
    usleep(200 * 1000);
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    printf("done\n");
    return 0;
}
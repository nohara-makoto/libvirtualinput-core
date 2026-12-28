/* SPDX-License-Identifier: MPL-2.0 */
/* P9: create a Sunshine-like MIX of virtual input devices via the legacy
 * uinput API (under the preload, producer role):
 *   touchscreen, pen tablet, gamepad A, gamepad B, keyboard, mouse.
 *
 * Each device advertises distinct capabilities so the udev shim must classify
 * by capability (not by name / event number / FF support).  The process holds
 * the devices open until killed.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int ufd = -1;

static void evbit(int c) { ioctl(ufd, UI_SET_EVBIT, c); }
static void keybit(int c) { ioctl(ufd, UI_SET_KEYBIT, c); }
static void relbit(int c) { ioctl(ufd, UI_SET_RELBIT, c); }
static void propbit(int c) { ioctl(ufd, UI_SET_PROPBIT, c); }
static void absbit(int c, int min, int max) {
    struct uinput_abs_setup s;
    memset(&s, 0, sizeof(s));
    s.code = c;
    s.absinfo.minimum = min;
    s.absinfo.maximum = max;
    ioctl(ufd, UI_ABS_SETUP, &s);
}

/* Each device needs its OWN /dev/uinput FD: the preload creates one virtual
 * device per FD.  The FD is kept open for the process lifetime. */
static int open_uinput(void) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open /dev/uinput: %s\n", strerror(errno)); return -1; }
    ufd = fd;
    return 0;
}

static void create(const char *name, int vendor, int product) {
    struct uinput_setup s;
    memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB;
    s.id.vendor = vendor;
    s.id.product = product;
    s.id.version = 1;
    snprintf(s.name, sizeof(s.name), "%s", name);
    if (ioctl(ufd, UI_DEV_SETUP, &s) < 0) {
        fprintf(stderr, "UI_DEV_SETUP %s: %s\n", name, strerror(errno));
        return;
    }
    if (ioctl(ufd, UI_DEV_CREATE) < 0)
        fprintf(stderr, "UI_DEV_CREATE %s: %s\n", name, strerror(errno));
    else
        printf("created %s\n", name);
}

int main(void) {
    /* touchscreen: direct + multitouch + BTN_TOUCH */
    if (open_uinput() == 0) {
        evbit(EV_ABS); evbit(EV_KEY);
        propbit(INPUT_PROP_DIRECT);
        keybit(BTN_TOUCH);
        absbit(ABS_MT_POSITION_X, 0, 4095);
        absbit(ABS_MT_POSITION_Y, 0, 4095);
        create("libvirtualhid Touchscreen", 0x1234, 0x0001);
    }

    /* pen tablet: pointer + BTN_TOOL_PEN + ABS_X/Y */
    if (open_uinput() == 0) {
        evbit(EV_ABS); evbit(EV_KEY);
        propbit(INPUT_PROP_POINTER);
        keybit(BTN_TOOL_PEN);
        absbit(ABS_X, 0, 4095);
        absbit(ABS_Y, 0, 4095);
        create("libvirtualhid Pen Tablet", 0x1234, 0x0002);
    }

    /* gamepad A and B: gamepad buttons + ABS_X/Y (no FF -> still a pad) */
    for (int p = 0; p < 2; p++) {
        if (open_uinput() != 0) continue;
        evbit(EV_KEY); evbit(EV_ABS);
        keybit(BTN_SOUTH); keybit(BTN_EAST); keybit(BTN_NORTH); keybit(BTN_WEST);
        keybit(BTN_TL); keybit(BTN_TR);
        absbit(ABS_X, -32768, 32767);
        absbit(ABS_Y, -32768, 32767);
        char nm[64];
        snprintf(nm, sizeof(nm), "libvirtualhid Gamepad %c", 'A' + p);
        create(nm, 0x1234, 0x0010 + p);
    }

    /* keyboard */
    if (open_uinput() == 0) {
        evbit(EV_KEY);
        keybit(KEY_A); keybit(KEY_B); keybit(KEY_C); keybit(KEY_1); keybit(KEY_ESC);
        create("libvirtualhid Keyboard", 0x1234, 0x0003);
    }

    /* mouse: relative + buttons */
    if (open_uinput() == 0) {
        evbit(EV_REL); evbit(EV_KEY);
        relbit(REL_X); relbit(REL_Y);
        keybit(BTN_LEFT); keybit(BTN_RIGHT);
        create("libvirtualhid Mouse", 0x1234, 0x0004);
    }

    printf("ready\n");
    fflush(stdout);
    for (;;) sleep(60);
    return 0;
}
// SPDX-License-Identifier: MPL-2.0
// vinput_inject — inject input via the standard Linux uinput API.
//
// Used by the P11-B end-to-end test.  Run under
//   vinputctl run --role=producer ... env VINPUT_PERSIST=1 vinput_inject ...
// With VINPUT_PERSIST=1 the preload attaches the created uinput device to the
// matching persistent logical device (keyboard / relative mouse), which the
// Xorg consumer reads — so the events reach Xorg end-to-end.
//
// Usage:
//   vinput_inject mouse <dx> <dy>     relative motion
//   vinput_inject key   <code> <value> key press/release (value 1/0)
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <linux/input.h>
#include <linux/uinput.h>

static int setup(int fd, const char *name, int kind) {
    /* kind: 0=keyboard, 1=mouse-rel, 2=mouse-abs */
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0) return 1;
    if (kind == 0) {
        for (int c = 1; c < 256; c++)
            if (ioctl(fd, UI_SET_KEYBIT, c) < 0) return 1;
    } else if (kind == 1) {
        if (ioctl(fd, UI_SET_EVBIT, EV_REL) < 0) return 1;
        if (ioctl(fd, UI_SET_RELBIT, REL_X) < 0) return 1;
        if (ioctl(fd, UI_SET_RELBIT, REL_Y) < 0) return 1;
        if (ioctl(fd, UI_SET_RELBIT, REL_WHEEL) < 0) return 1;
        if (ioctl(fd, UI_SET_RELBIT, REL_HWHEEL) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_LEFT) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_RIGHT) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_MIDDLE) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_SIDE) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_EXTRA) < 0) return 1;
    } else {
        if (ioctl(fd, UI_SET_EVBIT, EV_ABS) < 0) return 1;
        if (ioctl(fd, UI_SET_ABSBIT, ABS_X) < 0) return 1;
        if (ioctl(fd, UI_SET_ABSBIT, ABS_Y) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_LEFT) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_RIGHT) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_MIDDLE) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_SIDE) < 0) return 1;
        if (ioctl(fd, UI_SET_KEYBIT, BTN_EXTRA) < 0) return 1;
        struct uinput_abs_setup as;
        memset(&as, 0, sizeof(as));
        as.code = ABS_X;
        as.absinfo.maximum = 65535;
        if (ioctl(fd, UI_ABS_SETUP, &as) < 0) return 1;
        as.code = ABS_Y;
        as.absinfo.maximum = 65535;
        if (ioctl(fd, UI_ABS_SETUP, &as) < 0) return 1;
    }
    struct uinput_setup us;
    memset(&us, 0, sizeof(us));
    us.id.bustype = BUS_USB;
    us.id.vendor = 0x1234;
    us.id.product = kind == 0 ? 0x0003 : 0x0004;
    snprintf(us.name, sizeof(us.name), "%s", name);
    if (ioctl(fd, UI_DEV_SETUP, &us) < 0) return 1;
    if (ioctl(fd, UI_DEV_CREATE) < 0) return 1;
    return 0;
}

static void emit_batch(int fd, struct input_event *ev, int n) {
    ev[n].type = EV_SYN; ev[n].code = SYN_REPORT; ev[n].value = 0; n++;
    for (int i = 0; i < n; i++) { ev[i].time.tv_sec = 0; ev[i].time.tv_usec = 0; }
    if (write(fd, ev, sizeof(ev[0]) * (size_t)n) < 0) { perror("write"); }
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s mouse <dx> <dy> | abs <x> <y> | key <code> <value> | holdkey <code> <sec> | button <code> <value> | wheel <value> | hwheel <value>\n", argv[0]);
        return 2;
    }
    int kind = 0;
    const char *name = "vinput-inject-key";
    if (strcmp(argv[1], "mouse") == 0 || strcmp(argv[1], "wheel") == 0 || strcmp(argv[1], "hwheel") == 0 || strcmp(argv[1], "rbutton") == 0 || strcmp(argv[1], "holdrbutton") == 0 || strcmp(argv[1], "relsplit") == 0) { kind = 1; name = "vinput-inject-mouse"; }
    else if (strcmp(argv[1], "abs") == 0 || strcmp(argv[1], "button") == 0 || strcmp(argv[1], "holdbutton") == 0) { kind = 2; name = "vinput-inject-abs"; }
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) { perror("open /dev/uinput"); return 1; }
    if (setup(fd, name, kind) != 0) {
        perror("uinput setup"); close(fd); return 1;
    }
    struct input_event ev[8];
    int n = 0;
    if (strcmp(argv[1], "mouse") == 0) {
        if (argc < 4) { fprintf(stderr, "mouse needs dx dy\n"); return 2; }
        ev[n].type = EV_REL; ev[n].code = REL_X; ev[n].value = atoi(argv[2]); n++;
        ev[n].type = EV_REL; ev[n].code = REL_Y; ev[n].value = atoi(argv[3]); n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "abs") == 0) {
        if (argc < 4) { fprintf(stderr, "abs needs x y\n"); return 2; }
        ev[n].type = EV_ABS; ev[n].code = ABS_X; ev[n].value = atoi(argv[2]); n++;
        ev[n].type = EV_ABS; ev[n].code = ABS_Y; ev[n].value = atoi(argv[3]); n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "rbutton") == 0) {
        if (argc < 4) { fprintf(stderr, "rbutton needs code value\n"); return 2; }
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = atoi(argv[3]); n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "button") == 0) {
        if (argc < 4) { fprintf(stderr, "button needs code value\n"); return 2; }
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = atoi(argv[3]); n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "wheel") == 0 || strcmp(argv[1], "hwheel") == 0) {
        if (argc < 3) { fprintf(stderr, "wheel needs value\n"); return 2; }
        ev[n].type = EV_REL;
        ev[n].code = strcmp(argv[1], "wheel") == 0 ? REL_WHEEL : REL_HWHEEL;
        ev[n].value = atoi(argv[2]); n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "flood") == 0) {
        if (argc < 4) { fprintf(stderr, "flood needs code count\n"); return 2; }
        int code = atoi(argv[2]);
        int count = atoi(argv[3]);
        for (int i = 0; i < count; i++) {
            struct input_event fev[3];
            fev[0].type = EV_KEY; fev[0].code = (unsigned short)code; fev[0].value = (i % 2 == 0) ? 1 : 0;
            fev[1].type = EV_SYN; fev[1].code = SYN_REPORT; fev[1].value = 0;
            for (int k = 0; k < 2; k++) { fev[k].time.tv_sec = 0; fev[k].time.tv_usec = 0; }
            if (write(fd, fev, sizeof(fev[0]) * 2) < 0) { perror("write"); close(fd); return 1; }
        }
        /* final release so the ending state is deterministic */
        struct input_event fev[2];
        fev[0].type = EV_KEY; fev[0].code = (unsigned short)code; fev[0].value = 0;
        fev[1].type = EV_SYN; fev[1].code = SYN_REPORT; fev[1].value = 0;
        for (int k = 0; k < 2; k++) { fev[k].time.tv_sec = 0; fev[k].time.tv_usec = 0; }
        if (write(fd, fev, sizeof(fev[0]) * 2) < 0) { perror("write"); close(fd); return 1; }
    } else if (strcmp(argv[1], "shiftkey") == 0) {
        /* True simultaneous press from ONE long-lived producer (one-shot
         * producers auto-release on disconnect, so separate processes
         * cannot hold a chord): press shift, gap, press key, gap,
         * release key, gap, release shift. Args: shiftkey <shift> <key> <gap_ms> */
        if (argc < 5) { fprintf(stderr, "shiftkey needs shift key gap_ms\n"); return 2; }
        int sh = atoi(argv[2]), ky = atoi(argv[3]);
        long gap = atol(argv[4]) * 1000L;
        n = 0; ev[n].type = EV_KEY; ev[n].code = (unsigned short)sh; ev[n].value = 1; n++; emit_batch(fd, ev, n); usleep((useconds_t)gap);
        n = 0; ev[n].type = EV_KEY; ev[n].code = (unsigned short)ky; ev[n].value = 1; n++; emit_batch(fd, ev, n); usleep((useconds_t)gap);
        n = 0; ev[n].type = EV_KEY; ev[n].code = (unsigned short)ky; ev[n].value = 0; n++; emit_batch(fd, ev, n); usleep((useconds_t)gap);
        n = 0; ev[n].type = EV_KEY; ev[n].code = (unsigned short)sh; ev[n].value = 0; n++; emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "multichord") == 0) {
        /* Shift+A+B, release shift, then Ctrl while A/B still held, hold,
         * release all — from one producer. Test-only fixed sequence
         * (42,30,48,29). */
        static const struct { unsigned short code; int value; long gap_ms; } seq[] = {
            {42, 1, 200}, {30, 1, 200}, {48, 1, 200}, {42, 0, 200},
            {29, 1, 600}, {30, 0, 200}, {48, 0, 200}, {29, 0, 0},
        };
        for (size_t i = 0; i < sizeof(seq) / sizeof(seq[0]); i++) {
            n = 0; ev[n].type = EV_KEY; ev[n].code = seq[i].code; ev[n].value = seq[i].value; n++;
            emit_batch(fd, ev, n);
            if (seq[i].gap_ms) usleep((useconds_t)(seq[i].gap_ms * 1000L));
        }
    } else if (strcmp(argv[1], "relsplit") == 0) {
        /* Frame split across producer writes/consumer polls: argv[2] (default
         * 30) x REL_X=1 with no SYN_REPORT, pause 1s (consumer polls and
         * returns on EAGAIN), then the same again and the closing
         * SYN_REPORT. Two halves must stay <=63 events total per frame
         * because the preload producer buffers at most 64 pending events
         * before a SYN_REPORT. Sequence default 30+30=60. */
        int half_count = argc > 2 ? atoi(argv[2]) : 30;
        for (int half = 0; half < 2; half++) {
            for (int i = 0; i < half_count; i++) {
                struct input_event fev[1];
                fev[0].type = EV_REL; fev[0].code = REL_X; fev[0].value = 1;
                fev[0].time.tv_sec = 0; fev[0].time.tv_usec = 0;
                if (write(fd, fev, sizeof(fev[0])) < 0) { perror("write"); close(fd); return 1; }
            }
            sleep(1);
        }
        n = 0;
        ev[n].type = EV_SYN; ev[n].code = SYN_REPORT; ev[n].value = 0; n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "holdbutton") == 0 || strcmp(argv[1], "holdrbutton") == 0) {
        if (argc < 4) { fprintf(stderr, "holdbutton needs code sec\n"); return 2; }
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = 1; n++;
        emit_batch(fd, ev, n);
        sleep((unsigned)atoi(argv[3]));
        n = 0;
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = 0; n++;
        emit_batch(fd, ev, n);
    } else if (strcmp(argv[1], "holdkey") == 0) {
        if (argc < 4) { fprintf(stderr, "holdkey needs code sec\n"); return 2; }
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = 1; n++;
        emit_batch(fd, ev, n);
        sleep((unsigned)atoi(argv[3]));
        n = 0;
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = 0; n++;
        emit_batch(fd, ev, n);
    } else {
        if (argc < 4) { fprintf(stderr, "key needs code value\n"); return 2; }
        ev[n].type = EV_KEY; ev[n].code = (unsigned short)atoi(argv[2]); ev[n].value = atoi(argv[3]); n++;
        emit_batch(fd, ev, n);
    }

    usleep(100 * 1000); /* let the broker deliver */
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    return 0;
}

/* SPDX-License-Identifier: MPL-2.0
 * Synthetic Xbox360-compatible uinput producer for persistent gamepad
 * slot0 tests (CLOUD-3). Creates an 045e:028e pad with FF_RUMBLE,
 * emits one button+axis update, optionally releases and re-emits.
 * Usage: persist_gamepad_producer [hold_seconds] [second_hold_seconds]
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>
#include <poll.h>
#include <stdatomic.h>

static int bit_is_set(const unsigned long *bits, int code) {
    return (bits[code / (8 * sizeof(unsigned long))] >> (code % (8 * sizeof(unsigned long)))) & 1UL;
}

static void emit(int fd, int type, int code, int value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type; ev.code = code; ev.value = value;
    if (write(fd, &ev, sizeof(ev)) < 0) perror("write");
}

static atomic_int g_stop;
static void *ff_reader(void *arg) {
    int fd = *(int *)arg;
    while (!atomic_load(&g_stop)) {
        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n != (ssize_t)sizeof(ev)) { usleep(20000); continue; }
        if (ev.type == EV_UINPUT && ev.code == 1) { /* broker upload-request code (UI_BEGIN_FF_UPLOAD) */
            struct uinput_ff_upload up;
            memset(&up, 0, sizeof(up));
            up.request_id = (unsigned)ev.value;
            int brc = ioctl(fd, UI_BEGIN_FF_UPLOAD, &up);
            if (brc != 0) { printf("FF_BEGIN_FAIL rid=%u errno=%d\n", up.request_id, errno); fflush(stdout); }
            if (brc == 0) {
                printf("FF_UPLOAD rid=%u id=%d strong=%u weak=%u\n", up.request_id,
                       up.effect.id, up.effect.u.rumble.strong_magnitude,
                       up.effect.u.rumble.weak_magnitude);
                fflush(stdout);
                up.retval = 0;
                ioctl(fd, UI_END_FF_UPLOAD, &up);
            }
        } else if (ev.type == EV_UINPUT && ev.code == 2) { /* broker erase-request code */
            struct uinput_ff_erase er;
            memset(&er, 0, sizeof(er));
            er.request_id = (unsigned)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_ERASE, &er) == 0) {
                printf("FF_ERASE rid=%u effect=%u\n", er.request_id, er.effect_id);
                fflush(stdout);
                er.retval = 0;
                ioctl(fd, UI_END_FF_ERASE, &er);
            }
        } else if (ev.type == EV_FF) {
            printf("FF_PLAY code=%d value=%d\n", ev.code, ev.value);
            fflush(stdout);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    int hold1 = argc > 1 ? atoi(argv[1]) : 4;
    int hold2 = argc > 2 ? atoi(argv[2]) : 0;
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) { perror("open uinput"); return 1; }
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    ioctl(fd, UI_SET_EVBIT, EV_FF);
    for (int c = 0x130; c <= 0x139; c++) ioctl(fd, UI_SET_KEYBIT, c);
    ioctl(fd, UI_SET_FFBIT, FF_RUMBLE);
    struct uinput_abs_setup abs_setup[8];
    const struct { int code, min, max; } axes[8] = {
        {ABS_X, -32768, 32767}, {ABS_Y, -32768, 32767},
        {ABS_Z, 0, 255}, {ABS_RZ, 0, 255},
        {ABS_RX, -32768, 32767}, {ABS_RY, -32768, 32767},
        {ABS_HAT0X, -1, 1}, {ABS_HAT0Y, -1, 1},
    };
    for (int i = 0; i < 8; i++) {
        memset(&abs_setup[i], 0, sizeof(abs_setup[i]));
        abs_setup[i].code = axes[i].code;
        abs_setup[i].absinfo.minimum = axes[i].min;
        abs_setup[i].absinfo.maximum = axes[i].max;
        if (ioctl(fd, UI_ABS_SETUP, &abs_setup[i]) < 0) perror("UI_ABS_SETUP");
    }
    struct uinput_setup us;
    memset(&us, 0, sizeof(us));
    us.id.bustype = BUS_USB;
    us.id.vendor = 0x045e;
    us.id.product = 0x028e;
    us.id.version = 0x0114;
    snprintf(us.name, sizeof(us.name), "Xbox 360 Controller");
    if (ioctl(fd, UI_DEV_SETUP, &us) < 0) { perror("UI_DEV_SETUP"); return 1; }
    if (ioctl(fd, UI_DEV_CREATE) < 0) { perror("UI_DEV_CREATE"); return 1; }
    printf("created\n"); fflush(stdout);
    pthread_t th;
    pthread_create(&th, NULL, ff_reader, &fd);
    emit(fd, EV_KEY, BTN_SOUTH, 1);
    emit(fd, EV_ABS, ABS_X, 12000);
    emit(fd, EV_SYN, SYN_REPORT, 0);
    if (getenv("PERSIST_GAMEPAD_CYCLE")) {
        /* Repeat press/release so a late-joining consumer (e.g. a stream
         * client that only forwards changes) observes transitions. */
        while (!atomic_load(&g_stop)) {
            sleep(3);
            emit(fd, EV_KEY, BTN_SOUTH, 0);
            emit(fd, EV_ABS, ABS_X, 0);
            emit(fd, EV_SYN, SYN_REPORT, 0);
            sleep(3);
            if (atomic_load(&g_stop)) break;
            emit(fd, EV_KEY, BTN_SOUTH, 1);
            emit(fd, EV_ABS, ABS_X, 12000);
            emit(fd, EV_SYN, SYN_REPORT, 0);
        }
        emit(fd, EV_KEY, BTN_SOUTH, 0);
        emit(fd, EV_SYN, SYN_REPORT, 0);
    }
    sleep(hold1);
    emit(fd, EV_KEY, BTN_SOUTH, 0);
    emit(fd, EV_ABS, ABS_X, 0);
    emit(fd, EV_SYN, SYN_REPORT, 0);
    printf("released\n"); fflush(stdout);
    if (hold2 > 0) {
        sleep(hold2);
        emit(fd, EV_KEY, BTN_EAST, 1);
        emit(fd, EV_SYN, SYN_REPORT, 0);
        printf("second-press\n"); fflush(stdout);
        sleep(2);
        emit(fd, EV_KEY, BTN_EAST, 0);
        emit(fd, EV_SYN, SYN_REPORT, 0);
    }
    atomic_store(&g_stop, 1);
    pthread_join(th, NULL);
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    printf("done\n");
    return 0;
}

/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 2: synthetic motion producer.
 *
 * Creates TWO virtual devices on one broker, associated by a shared, non-empty
 * UNIQ:
 *   - Gamepad: ordinary buttons/axes + FF_RUMBLE.
 *   - Motion sensor: INPUT_PROP_ACCELEROMETER + ABS_X/Y/Z (accel),
 *     ABS_RX/RY/RZ (gyro), MSC_TIMESTAMP.
 *
 * argv[1] = UNIQ (default "motion-A").
 * argv[2] = variant: "A" or "B" -> constant, distinct known values; absent ->
 *           time-varying A/B patterns (~1 s each, legacy behaviour).
 *
 * When VINPUT_FF_FEEDBACK is set, the producer also polls the feedback FD and
 * prints "ff <strong> <weak>" for each rumble it receives (same-producer FF
 * roundtrip).
 */
#define _GNU_SOURCE
#include "virtualinput.h"

#include <errno.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static long long now_us(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

static int submit_checked(vi_context *ctx, vi_device_id id, const vi_event *ev, size_t n,
                         const char *what) {
    int r = vi_submit(ctx, id, ev, n);
    if (r < 0) {
        if (r == -EAGAIN) return -EAGAIN; /* rate limited: caller retries */
        fprintf(stderr, "submit %s failed: %d\n", what, r);
    }
    return r;
}

int main(int argc, char **argv) {
    const char *uniq = (argc > 1 && argv[1][0]) ? argv[1] : "motion-A";
    int variant = 0; /* 0 = time-based, 1 = A, 2 = B */
    if (argc > 2 && argv[2][0]) {
        if (argv[2][0] == 'A') variant = 1;
        else if (argv[2][0] == 'B') variant = 2;
    }
    int ff_feedback = getenv("VINPUT_FF_FEEDBACK") != NULL;

    vi_options opt;
    memset(&opt, 0, sizeof(opt));
    opt.struct_size = sizeof(opt);
    opt.abi_version = 1;

    vi_context *ctx = NULL;
    if (vi_connect(&opt, &ctx) < 0) { fprintf(stderr, "connect failed\n"); return 1; }

    vi_device_desc gd;
    memset(&gd, 0, sizeof(gd));
    gd.struct_size = sizeof(gd);
    gd.abi_version = 1;
    gd.kind = 1;
    gd.bustype = BUS_USB; gd.vendor = 0x045e; gd.product = 0x028e; gd.version = 0x0114;
    gd.name = "Motion Gamepad";
    gd.uniq = uniq;
    uint16_t gkeys[] = { BTN_SOUTH, BTN_EAST };
    gd.keys = gkeys; gd.key_count = 2;
    vi_abs_desc gabs[] = {
        { ABS_X, -32768, 32767, 0, 0, 1, 0 },
        { ABS_Y, -32768, 32767, 0, 0, 1, 0 },
    };
    gd.abs = gabs; gd.abs_count = 2;
    uint16_t gff[] = { FF_RUMBLE };
    gd.ff = gff; gd.ff_count = 1; gd.ff_effects_max = 10;
    vi_device_id gpad = 0;
    if (vi_create(ctx, &gd, &gpad) < 0) { fprintf(stderr, "create gamepad failed\n"); return 1; }

    vi_device_desc sd;
    memset(&sd, 0, sizeof(sd));
    sd.struct_size = sizeof(sd);
    sd.abi_version = 1;
    sd.kind = 1;
    sd.bustype = BUS_USB; sd.vendor = 0x045e; sd.product = 0x028e; sd.version = 0x0114;
    sd.name = "Motion Sensor";
    sd.uniq = uniq;
    uint16_t sprops[] = { INPUT_PROP_ACCELEROMETER };
    sd.props = sprops; sd.prop_count = 1;
    vi_abs_desc sabs[] = {
        { ABS_X, -100, 100, 0, 0, 100, 0 },
        { ABS_Y, -100, 100, 0, 0, 100, 0 },
        { ABS_Z, -100, 100, 0, 0, 100, 0 },
        { ABS_RX, -20000, 20000, 0, 0, 100, 0 },
        { ABS_RY, -20000, 20000, 0, 0, 100, 0 },
        { ABS_RZ, -20000, 20000, 0, 0, 100, 0 },
    };
    sd.abs = sabs; sd.abs_count = 6;
    uint16_t smsc[] = { MSC_TIMESTAMP };
    sd.msc = smsc; sd.msc_count = 1;
    vi_device_id sensor = 0;
    if (vi_create(ctx, &sd, &sensor) < 0) { fprintf(stderr, "create sensor failed\n"); return 1; }

    int ffd = vi_get_poll_fd(ctx);
    printf("ready %u %u\n", (unsigned)gpad, (unsigned)sensor);
    fflush(stdout);

    for (;;) {
        vi_event ge[1];
        ge[0].type = EV_KEY; ge[0].code = BTN_SOUTH; ge[0].value = 1;
        if (submit_checked(ctx, gpad, ge, 1, "gamepad") == -EAGAIN) { usleep(1000); continue; }

        int ax, ay, az, gx, gy, gz;
        if (variant == 1) {
            ax = 20; ay = -40; az = 60; gx = 3000; gy = -6000; gz = 9000;
        } else if (variant == 2) {
            ax = -30; ay = 50; az = -70; gx = -4000; gy = 7000; gz = -11000;
        } else {
            int sx = ((now_us() / 1000000) % 2) ? -1 : 1; /* alternate ~1 s */
            ax = 50 * sx; ay = -25 * sx; az = 100 * sx;
            gx = 9000 * sx; gy = -4500 * sx; gz = 18000 * sx;
        }
        vi_event se[7];
        se[0].type = EV_ABS; se[0].code = ABS_X;  se[0].value = ax;
        se[1].type = EV_ABS; se[1].code = ABS_Y;  se[1].value = ay;
        se[2].type = EV_ABS; se[2].code = ABS_Z;  se[2].value = az;
        se[3].type = EV_ABS; se[3].code = ABS_RX; se[3].value = gx;
        se[4].type = EV_ABS; se[4].code = ABS_RY; se[4].value = gy;
        se[5].type = EV_ABS; se[5].code = ABS_RZ; se[5].value = gz;
        se[6].type = EV_MSC; se[6].code = MSC_TIMESTAMP; se[6].value = (int32_t)now_us();
        if (submit_checked(ctx, sensor, se, 7, "sensor") == -EAGAIN) { usleep(1000); continue; }

        if (ff_feedback && ffd >= 0) {
            struct pollfd p = { .fd = ffd, .events = POLLIN };
            if (poll(&p, 1, 0) > 0) {
                vi_feedback fb;
                while (vi_next_feedback(ctx, &fb, sizeof(fb)) == 0)
                    printf("ff %d %d\n", fb.strong, fb.weak), fflush(stdout);
            }
        }

        usleep(10 * 1000); /* ~100 Hz */
    }
    return 0;
}
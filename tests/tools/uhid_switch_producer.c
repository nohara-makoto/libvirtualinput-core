/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3d: Switch Pro UHID producer (test).
 *
 * Creates a virtual UHID device with the Switch Pro identity (vendor 0x057e,
 * product 0x2009, version 0x0210) and streams 0x30 input reports produced by
 * the vendored upstream packer (tests/upstream/switch_pro_pack.c, PR #114).
 * The broker converts these into a Gamepad evdev + Motion Sensor evdev.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <linux/input.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

#include "switch_pro_pack.h"

/* Exact Switch Pro HID report descriptor from libvirtualhid
 * make_switch_pro_report_descriptor() (commit 70f9843, src/core/profiles.cpp).
 * The broker validates this to identify the product profile. */
static const unsigned char rdesc[] = {
    0x05, 0x01, 0x15, 0x00, 0x09, 0x04, 0xa1, 0x01, 0x85, 0x30, 0x05, 0x01,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0a, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01,
    0x95, 0x0a, 0x55, 0x00, 0x65, 0x00, 0x81, 0x02, 0x05, 0x09, 0x19, 0x0b,
    0x29, 0x0e, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81, 0x02,
    0x75, 0x01, 0x95, 0x02, 0x81, 0x03, 0x0b, 0x01, 0x00, 0x01, 0x00, 0xa1,
    0x00, 0x0b, 0x30, 0x00, 0x01, 0x00, 0x0b, 0x31, 0x00, 0x01, 0x00, 0x0b,
    0x32, 0x00, 0x01, 0x00, 0x0b, 0x35, 0x00, 0x01, 0x00, 0x15, 0x00, 0x27,
    0xff, 0xff, 0x00, 0x00, 0x75, 0x10, 0x95, 0x04, 0x81, 0x02, 0xc0, 0x0b,
    0x39, 0x00, 0x01, 0x00, 0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3b,
    0x01, 0x65, 0x14, 0x75, 0x04, 0x95, 0x01, 0x81, 0x02, 0x05, 0x09, 0x19,
    0x0f, 0x29, 0x12, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81,
    0x02, 0x75, 0x08, 0x95, 0x34, 0x81, 0x03, 0x06, 0x00, 0xff, 0x85, 0x21,
    0x09, 0x01, 0x75, 0x08, 0x95, 0x3f, 0x81, 0x03, 0x85, 0x81, 0x09, 0x02,
    0x75, 0x08, 0x95, 0x3f, 0x81, 0x03, 0x85, 0x01, 0x09, 0x03, 0x75, 0x08,
    0x95, 0x3f, 0x91, 0x83, 0x85, 0x10, 0x09, 0x04, 0x75, 0x08, 0x95, 0x3f,
    0x91, 0x83, 0x85, 0x80, 0x09, 0x05, 0x75, 0x08, 0x95, 0x3f, 0x91, 0x83,
    0x85, 0x82, 0x09, 0x06, 0x75, 0x08, 0x95, 0x3f, 0x91, 0x83, 0xc0,
};

static int read_start(int fd) {
    for (int i = 0; i < 300; i++) {
        struct uhid_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n >= 4) return 0;
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) return -1;
        usleep(10 * 1000);
    }
    return -1;
}

int main(int argc, char **argv) {
    const char *uniq = (argc > 1 && argv[1][0]) ? argv[1] : "switchpro-test";
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Nintendo Switch Pro Controller");
    snprintf((char *)ev.u.create2.uniq, sizeof(ev.u.create2.uniq), "%s", uniq);
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    ev.u.create2.bus = BUS_BLUETOOTH;
    ev.u.create2.vendor = 0x057e;
    ev.u.create2.product = 0x2009;
    ev.u.create2.version = 0x0210;
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "CREATE2: %s\n", strerror(errno)); return 1; }
    if (read_start(fd) != 0) { fprintf(stderr, "no START\n"); return 1; }
    printf("ready\n");
    fflush(stdout);

    sp_state st;
    memset(&st, 0, sizeof(st));
    st.buttons = (1u << SP_BTN_A) | (1u << SP_BTN_DPAD_UP);
    st.left_stick = (sp_vec3){ 0.5f, -0.5f, 0.0f };
    st.right_stick = (sp_vec3){ 0.25f, -0.25f, 0.0f };
    st.left_trigger = 0.0f;
    st.right_trigger = 0.0f;
    st.has_accel = 1;
    st.accel = (sp_vec3){ 0.0f, 9.80665f, 0.0f };
    st.has_gyro = 1;
    st.gyro = (sp_vec3){ 0.0f, 0.0f, 90.0f };
    /* Optional portable IMU override: <uniq> ax ay az gx gy gz.
     * Lets the all-axes integration test drive each axis positive/negative. */
    if (argc >= 8) {
        st.accel = (sp_vec3){ strtof(argv[2], NULL), strtof(argv[3], NULL), strtof(argv[4], NULL) };
        st.gyro = (sp_vec3){ strtof(argv[5], NULL), strtof(argv[6], NULL), strtof(argv[7], NULL) };
    }

    /* Optional periodic EAST-button toggle (SP_TOGGLE_Y=1): a constant
     * stream is suppressed by kernel-style duplicate filtering in the
     * broker, so tests that count delivered events on a fresh reader
     * need an actually-changing input (as real hardware noise provides). */
    const int toggle_y = getenv("SP_TOGGLE_Y") != NULL;
    long iter = 0;
    /* SP_VARY=1 (Stage 26): alternate two distinct portable IMU vectors
     * every ~1 s, emulating real hardware jitter (constant values are
     * legitimately suppressed/send-once by downstream change gates). */
    const int vary = getenv("SP_VARY") != NULL;
    long vary_iter = 0;
    int vary_phase = 0;
    for (;;) {
        if (vary && (vary_iter++ % 100) == 0) {
            vary_phase = !vary_phase;
            if (vary_phase) {
                st.accel = (sp_vec3){ 2.0f, -3.0f, 4.0f };
                st.gyro = (sp_vec3){ 30.0f, -60.0f, 90.0f };
            } else {
                st.accel = (sp_vec3){ -1.0f, 5.0f, -2.0f };
                st.gyro = (sp_vec3){ -45.0f, 15.0f, -30.0f };
            }
        }
        if (toggle_y && (iter++ % 50) == 0)
            st.buttons ^= (1u << SP_BTN_Y);
        uint8_t report[64];
        sp_pack_input_report(&st, report);

        uint8_t buf[4 + 2 + 64];
        uint32_t ty = UHID_INPUT2;
        memcpy(buf, &ty, 4);
        uint16_t size = 64;
        memcpy(buf + 4, &size, 2);
        memcpy(buf + 6, report, 64);
        if (write(fd, buf, sizeof(buf)) < 0) {
            fprintf(stderr, "INPUT2: %s\n", strerror(errno));
            return 1;
        }
        /* Drain async events; respond to 0x01 subcommands with 0x21. */
        struct uhid_event e2;
        ssize_t rn;
        while ((rn = read(fd, &e2, sizeof(e2))) >= 4) {
            if (e2.type != UHID_OUTPUT) continue;
            const uint8_t *rep = e2.u.output.data;
            size_t rlen = e2.u.output.size;
            int lo = 0, hi = 0;
            if (sp_decode_rumble(rep, rlen, &lo, &hi)) {
                printf("rumble %d %d\n", lo, hi);
                fflush(stdout);
            }
            uint8_t reply[64];
            if (sp_make_reply(rep, rlen, reply)) {
                printf("subcmd 0x%02x\n", ((const uint8_t *)&e2 + 4)[10]);
                fflush(stdout);
                uint8_t buf[4 + 2 + 64];
                uint32_t ty = UHID_INPUT2;
                memcpy(buf, &ty, 4);
                uint16_t sz = 64;
                memcpy(buf + 4, &sz, 2);
                memcpy(buf + 6, reply, 64);
                if (write(fd, buf, sizeof(buf)) < 0) {
                    fprintf(stderr, "reply write: %s\n", strerror(errno));
                    return 1;
                }
            }
        }
        usleep(10 * 1000);
    }
    return 0;
}
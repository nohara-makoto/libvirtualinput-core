// SPDX-License-Identifier: MPL-2.0
// P16c strict UHID test producer: logs every broker/kernel -> creator
// UHID event with exact fields (GET/SET_REPORT id/rnum/rtype/size/data,
// OUTPUT size/rtype/data) and replies deterministically. Used to compare
// the byte-level protocol behaviour of the real kernel UHID path with
// libvirtualinput's broker on identical hidraw operations. Unlike
// libvirtualhid it does not tolerate loosely-typed replies.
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

static void print_hex(const char *label, const unsigned char *p, int n) {
    printf("%s", label);
    for (int i = 0; i < n; i++) printf("%02x", p[i]);
    printf("\n");
    fflush(stdout);
}

int main(int argc, char **argv) {
    const char *uniq = (argc > 1 && argv[1][0]) ? argv[1] : "strict1";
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
    st.has_accel = 1;
    st.accel = (sp_vec3){ 0.0f, 9.80665f, 0.0f };
    st.has_gyro = 1;
    st.gyro = (sp_vec3){ 0.0f, 0.0f, 90.0f };

    for (;;) {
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
        struct uhid_event e2;
        ssize_t rn;
        while ((rn = read(fd, &e2, sizeof(e2))) >= 4) {
            if (e2.type == UHID_GET_REPORT) {
                printf("EV GET id=%u rnum=%u rtype=%u\n", e2.u.get_report.id,
                       e2.u.get_report.rnum, e2.u.get_report.rtype);
                fflush(stdout);
                struct uhid_event rep;
                memset(&rep, 0, sizeof(rep));
                rep.type = UHID_GET_REPORT_REPLY;
                rep.u.get_report_reply.id = e2.u.get_report.id;
                rep.u.get_report_reply.err = 0;
                unsigned sz = e2.u.get_report.rnum == 5 ? 41 : 9;
                rep.u.get_report_reply.size = (uint16_t)sz;
                for (unsigned i = 0; i < sz; i++)
                    rep.u.get_report_reply.data[i] = (uint8_t)(e2.u.get_report.rnum + i);
                if (write(fd, &rep, sizeof(rep)) < 0)
                    fprintf(stderr, "GET_REPLY write: %s\n", strerror(errno));
            } else if (e2.type == UHID_SET_REPORT) {
                printf("EV SET id=%u rnum=%u rtype=%u size=%u data=",
                       e2.u.set_report.id, e2.u.set_report.rnum,
                       e2.u.set_report.rtype, e2.u.set_report.size);
                for (int i = 0; i < e2.u.set_report.size; i++) printf("%02x", e2.u.set_report.data[i]);
                printf("\n");
                fflush(stdout);
                struct uhid_event rep;
                memset(&rep, 0, sizeof(rep));
                rep.type = UHID_SET_REPORT_REPLY;
                rep.u.set_report_reply.id = e2.u.set_report.id;
                rep.u.set_report_reply.err = 0;
                if (write(fd, &rep, sizeof(rep)) < 0)
                    fprintf(stderr, "SET_REPLY write: %s\n", strerror(errno));
            } else if (e2.type == UHID_OUTPUT) {
                printf("EV OUT size=%u rtype=%u data=", e2.u.output.size, e2.u.output.rtype);
                for (int i = 0; i < e2.u.output.size; i++) printf("%02x", e2.u.output.data[i]);
                printf("\n");
                fflush(stdout);
                uint8_t reply[64];
                if (e2.u.output.size >= 11 && sp_make_reply(e2.u.output.data, e2.u.output.size, reply)) {
                    printf("EV SUBCMD 0x%02x\n", e2.u.output.data[10]);
                    fflush(stdout);
                    uint8_t rbuf[4 + 2 + 64];
                    uint32_t rty = UHID_INPUT2;
                    memcpy(rbuf, &rty, 4);
                    uint16_t sz = 64;
                    memcpy(rbuf + 4, &sz, 2);
                    memcpy(rbuf + 6, reply, 64);
                    if (write(fd, rbuf, sizeof(rbuf)) < 0)
                        fprintf(stderr, "subcmd reply write: %s\n", strerror(errno));
                }
            } else if (e2.type == UHID_OPEN) {
                printf("EV OPEN\n");
                fflush(stdout);
            } else if (e2.type == UHID_CLOSE) {
                printf("EV CLOSE\n");
                fflush(stdout);
            } else {
                printf("EV TYPE%u\n", e2.type);
                fflush(stdout);
            }
        }
        usleep(10 * 1000);
    }
}

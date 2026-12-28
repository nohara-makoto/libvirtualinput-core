/* SPDX-License-Identifier: MPL-2.0 */
/* P11 kernel differential capture (test, NOT an upstream modification).
 *
 * Creates a Switch Pro UHID device and captures the raw 0x10 rumble output
 * reports produced by the force-feedback engine behind it:
 *   - real kernel path: run WITHOUT preload -> the kernel's hid-nintendo
 *     driver (CONFIG_NINTENDO_FF) produces the 0x10 reports.
 *   - libvirtualinput path: run WITH libvinput-preload.so
 *     (VINPUT_MODE=virtual, VINPUT_ROLE=producer) -> vinputd produces the
 *     0x10 reports.
 *
 * Output (stdout, one per line):
 *   READY
 *   RUMBLE <hex bytes> <monotonic_ms>
 *   SUBCMD <hex byte> <monotonic_ms>
 *
 * argv[1] = run duration in seconds (default 5).
 *
 * The capture does NOT send input reports; it only replies to the subcommands
 * hid-nintendo emits during its probe.  This keeps the probe handshake
 * reliable (hid-nintendo's joycon_init waits for subcommand replies).  The
 * FF engine produces 0x10 output reports independently of input state, so
 * omitting input reports does not affect the rumble output under test.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <linux/input.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>

#include "switch_pro_pack.h"

/* Exact Switch Pro HID report descriptor (libvirtualhid 70f9843). */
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

static long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

/* Unique identifier for this UHID device instance, printed on stdout so the
 * orchestrating shell script can match the created device in sysfs by its
 * device uniq attribute.  Using a per-run uniq prevents confusion with
 * pre-existing physical controllers. */
static char g_uniq[64];

static void make_uniq(void) {
    snprintf(g_uniq, sizeof(g_uniq), "ff-kdiff-%ld", (long)getpid());
}

static int uhid_destroy(int fd) {
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_DESTROY;
    ssize_t n = write(fd, &ev, sizeof(ev));
    if (n < 0) { fprintf(stderr, "DESTROY: %s\n", strerror(errno)); return -1; }
    if ((size_t)n != sizeof(ev)) { fprintf(stderr, "DESTROY short write: %zd\n", n); return -1; }
    return 0;
}

static int send_reply(int fd, const uint8_t *rep, size_t rlen) {
    uint8_t reply[64];
    if (!sp_make_reply(rep, rlen, reply)) return 0;
    uint8_t buf[4 + 2 + 64];
    uint32_t ty = UHID_INPUT2;
    memcpy(buf, &ty, 4);
    uint16_t sz = 64;
    memcpy(buf + 4, &sz, 2);
    memcpy(buf + 6, reply, 64);
    ssize_t n = write(fd, buf, sizeof(buf));
    if (n < 0) { fprintf(stderr, "reply write: %s\n", strerror(errno)); return -1; }
    if ((size_t)n != sizeof(buf)) { fprintf(stderr, "reply short write: %zd\n", n); return -1; }
    return 1;
}

static int wait_start(int fd) {
    /* Wait for the first uhid event.  Probe subcommands are answered by the
     * main loop once it starts; hid-nintendo retries a subcommand after a
     * timeout, so the retry is answered there. */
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
    int seconds = argc > 1 ? atoi(argv[1]) : 5;
    int rc = 0;
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Nintendo Switch Pro Controller");
    make_uniq();
    snprintf((char *)ev.u.create2.uniq, sizeof(ev.u.create2.uniq), "%s", g_uniq);
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    ev.u.create2.bus = BUS_BLUETOOTH;
    ev.u.create2.vendor = 0x057e;
    ev.u.create2.product = 0x2009;
    ev.u.create2.version = 0x0210;
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "CREATE2: %s\n", strerror(errno)); rc = 1; goto done; }
    if (wait_start(fd) != 0) { fprintf(stderr, "no START\n"); rc = 1; goto done; }
    printf("READY\n");
    printf("UNIQ %s\n", g_uniq);
    fflush(stdout);

    /* Input report state fed to the device once the probe has completed.
     * hid-nintendo only generates FF output reports while input reports flow,
     * so input reports are started after the probe handshake (subcmd 0x38).
     */
    sp_state st;
    memset(&st, 0, sizeof(st));
    st.has_accel = 1; st.accel = (sp_vec3){ 0.0f, 9.80665f, 0.0f };
    st.has_gyro = 1;  st.gyro = (sp_vec3){ 0.0f, 0.0f, 0.0f };
    int probe_done = 0;

    long deadline = now_ms() + (long)seconds * 1000;
    while (now_ms() < deadline) {
        struct uhid_event e2;
        ssize_t n = read(fd, &e2, sizeof(e2));
        if (n < 4) {
            if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                fprintf(stderr, "read: %s\n", strerror(errno));
                rc = 1; goto done;
            }
            /* Once probed, keep the input report stream alive so the FF
             * engine keeps generating 0x10 output reports. */
            if (probe_done) {
                uint8_t report[64];
                sp_pack_input_report(&st, report);
                uint8_t buf[4 + 2 + 64];
                uint32_t ty = UHID_INPUT2;
                memcpy(buf, &ty, 4);
                uint16_t sz = 64;
                memcpy(buf + 4, &sz, 2);
                memcpy(buf + 6, report, 64);
                ssize_t w = write(fd, buf, sizeof(buf));
                if (w < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                    fprintf(stderr, "INPUT2 write: %s\n", strerror(errno));
                    rc = 1; goto done;
                }
            }
            usleep(10 * 1000);
            continue;
        }
        if (e2.type != UHID_OUTPUT) continue;
        const uint8_t *rep = e2.u.output.data;
        size_t rlen = e2.u.output.size;
        if (rlen >= 1 && rep[0] == 0x10) {
            printf("RUMBLE");
            for (size_t i = 0; i < rlen; i++) printf(" %02x", rep[i]);
            printf(" %ld\n", now_ms());
            fflush(stdout);
        } else {
            if (send_reply(fd, rep, rlen) < 0) { rc = 1; goto done; }
            if (rlen > 10) {
                printf("SUBCMD %02x %ld\n", rep[10], now_ms());
                fflush(stdout);
                if (rep[10] == 0x38) probe_done = 1;
            }
        }
    }
done:
    uhid_destroy(fd);
    return rc;
}

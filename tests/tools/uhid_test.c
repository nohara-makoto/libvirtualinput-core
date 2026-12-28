/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: UHID transport lifecycle (official Linux UAPI).
 *
 * Sync write() returns the real error (EINVAL/EALREADY).  Async START/STOP
 * are read from the event FD.  Transport only -- no HID profile conversion.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static int wr(int fd, uint32_t type, const void *payload, size_t len) {
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    if (payload && len) memcpy((char *)&ev + 4, payload, len); /* past the 4-byte type */
    return write(fd, &ev, sizeof(ev)) < 0 ? -1 : 0;
}

static int rd_type(int fd, uint32_t *out) {
    for (int i = 0; i < 300; i++) {
        struct uhid_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n >= 4) { *out = ev.type; return 0; }
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) return -1;
        usleep(10 * 1000);
    }
    return -1;
}

int main(void) {
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    /* INPUT2 before CREATE -> EINVAL (sync). */
    if (wr(fd, UHID_INPUT2, NULL, 0) == 0 || errno != EINVAL) {
        fprintf(stderr, "INPUT2 before CREATE: expected EINVAL (errno=%d)\n", errno);
        return 1;
    }
    /* DESTROY before CREATE -> EINVAL. */
    if (wr(fd, UHID_DESTROY, NULL, 0) == 0 || errno != EINVAL) {
        fprintf(stderr, "DESTROY before CREATE: expected EINVAL\n");
        return 1;
    }

    /* CREATE2 with a valid minimal HID report descriptor. */
    static const unsigned char rdesc[] = {
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0xc0,
    };
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Test UHID");
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "CREATE2 write fail\n"); return 1; }
    uint32_t t = 0;
    if (rd_type(fd, &t) != 0 || t != UHID_START) { fprintf(stderr, "no START (t=%u)\n", t); return 1; }

    /* Duplicate CREATE2 -> EALREADY (sync). */
    if (wr(fd, UHID_CREATE2, NULL, 0) == 0 || errno != EALREADY) {
        fprintf(stderr, "duplicate CREATE2: expected EALREADY (errno=%d)\n", errno);
        return 1;
    }

    /* INPUT2 accepted (size=4 + 4 bytes). */
    unsigned char in2[6] = { 4, 0, 1, 2, 3, 4 };
    if (wr(fd, UHID_INPUT2, in2, sizeof(in2)) != 0) { fprintf(stderr, "INPUT2 write fail\n"); return 1; }

    /* DESTROY -> STOP, then re-CREATE2 -> START. */
    if (wr(fd, UHID_DESTROY, NULL, 0) != 0) { fprintf(stderr, "DESTROY write fail\n"); return 1; }
    if (rd_type(fd, &t) != 0 || t != UHID_STOP) { fprintf(stderr, "no STOP (t=%u)\n", t); return 1; }
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Test UHID");
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "re-CREATE2 write fail\n"); return 1; }
    if (rd_type(fd, &t) != 0 || t != UHID_START) { fprintf(stderr, "no re-START (t=%u)\n", t); return 1; }
    if (wr(fd, UHID_DESTROY, NULL, 0) != 0) { fprintf(stderr, "DESTROY2 write fail\n"); return 1; }
    if (rd_type(fd, &t) != 0 || t != UHID_STOP) { fprintf(stderr, "no STOP2 (t=%u)\n", t); return 1; }

    /* rd_size=0 -> EINVAL (state is Uncreated again). */
    if (wr(fd, UHID_CREATE2, NULL, 0) == 0 || errno != EINVAL) {
        fprintf(stderr, "CREATE2 rd_size=0: expected EINVAL (errno=%d)\n", errno);
        return 1;
    }

    /* Maximum descriptor (4096 bytes) -> START. */
    static unsigned char big[4096];
    for (size_t i = 0; i < sizeof(big); i++) big[i] = (unsigned char)(i & 0xff);
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Max UHID");
    ev.u.create2.rd_size = (unsigned short)sizeof(big);
    memcpy(ev.u.create2.rd_data, big, sizeof(big));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "max CREATE2 write fail\n"); return 1; }
    if (rd_type(fd, &t) != 0 || t != UHID_START) { fprintf(stderr, "no max START (t=%u)\n", t); return 1; }
    if (wr(fd, UHID_DESTROY, NULL, 0) != 0) { fprintf(stderr, "max DESTROY write fail\n"); return 1; }
    if (rd_type(fd, &t) != 0 || t != UHID_STOP) { fprintf(stderr, "no max STOP (t=%u)\n", t); return 1; }

    close(fd);
    printf("uhid ok\n");
    return 0;
}
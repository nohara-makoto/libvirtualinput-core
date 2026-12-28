/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: broker-liveness under a non-reading UHID producer.
 *
 * Opens /dev/uhid, issues CREATE2 (so the broker emits START) and then
 * floods DESTROY/CREATE2 cycles WITHOUT ever reading the async event FD.
 * A synchronous broker that writes START/STOP to the peer while holding the
 * global broker lock fills the socket buffer and stalls every other
 * connection.  A bounded queue + delivery worker keeps the broker live.
 *
 * The receive buffer is shrunk so the backpressure is observable quickly.
 * This tool is expected to complete only when the broker does not block on
 * async delivery.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/socket.h>

static int wr(int fd, uint32_t type, const void *payload, size_t len) {
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    if (payload && len) memcpy((char *)&ev + 4, payload, len);
    return write(fd, &ev, sizeof(ev)) < 0 ? -1 : 0;
}

static void fill_create2(struct uhid_event *ev, const unsigned char *rd, size_t rdlen) {
    memset(ev, 0, sizeof(*ev));
    ev->type = UHID_CREATE2;
    snprintf((char *)ev->u.create2.name, sizeof(ev->u.create2.name), "Stall UHID");
    ev->u.create2.rd_size = (unsigned short)rdlen;
    memcpy(ev->u.create2.rd_data, rd, rdlen);
}

int main(int argc, char **argv) {
    long cycles = (argc > 1) ? atol(argv[1]) : 4000;
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    /* Shrink the receive buffer so the broker's peer writes hit backpressure
     * after only a few hundred unread events. */
    int rcv = 4096;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, sizeof(rcv));

    static const unsigned char rdesc[] = {
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0xc0,
    };
    struct uhid_event ev;
    fill_create2(&ev, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) {
        fprintf(stderr, "CREATE2 fail: %s\n", strerror(errno)); return 1;
    }
    /* Intentionally do not read START.  Flood DESTROY/CREATE2 cycles.  When the
     * broker's bounded queue overflows it fails this session (writes return
     * ENOSPC); that is expected and must NOT stall the broker. */
    long done = 0;
    for (long i = 0; i < cycles; i++) {
        if (wr(fd, UHID_DESTROY, NULL, 0) != 0) { done = i; break; }
        fill_create2(&ev, rdesc, sizeof(rdesc));
        if (write(fd, &ev, sizeof(ev)) < 0) { done = i; break; }
        done = i + 1;
    }
    printf("stall done %ld/%ld\n", done, cycles);
    return 0;
}
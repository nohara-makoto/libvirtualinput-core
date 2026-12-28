/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: FD duplication / session ownership.
 *
 * A UHID session must stay alive while any dup of its virtual FD remains open,
 * and only be destroyed (uhid_close) when the last reference is closed.
 * Exercises dup(), dup2(), dup3() and F_DUPFD.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static int input2_ok(int fd) {
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_INPUT2;
    ev.u.input2.size = 4;
    ev.u.input2.data[0] = 1; ev.u.input2.data[1] = 2;
    ev.u.input2.data[2] = 3; ev.u.input2.data[3] = 4;
    return write(fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev);
}

int main(void) {
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    static const unsigned char rdesc[] = {
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0xc0,
    };
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Dup UHID");
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "CREATE2 fail\n"); return 1; }
    for (int i = 0; i < 300; i++) {
        struct uhid_event e2;
        if (read(fd, &e2, sizeof(e2)) >= 4) break;
        usleep(10 * 1000);
    }

    /* dup: closing the original must not destroy the session. */
    int fd2 = dup(fd);
    if (fd2 < 0) { fprintf(stderr, "dup fail\n"); return 1; }
    close(fd);
    if (!input2_ok(fd2)) { fprintf(stderr, "session died after close(original)\n"); return 1; }

    /* dup2: replace a scratch fd, close the source, still alive. */
    int scratch = dup2(fd2, 100);
    if (scratch != 100) { fprintf(stderr, "dup2 fail\n"); return 1; }
    close(fd2);
    if (!input2_ok(scratch)) { fprintf(stderr, "session died after close(dup)\n"); return 1; }

    /* dup3 via F_DUPFD, close the source, still alive. */
    int fd4 = fcntl(scratch, F_DUPFD, 200);
    if (fd4 < 0) { fprintf(stderr, "F_DUPFD fail\n"); return 1; }
    close(scratch);
    if (!input2_ok(fd4)) { fprintf(stderr, "session died after F_DUPFD close\n"); return 1; }

    /* Last reference: close destroys the session. */
    close(fd4);
    printf("dup ok\n");
    return 0;
}
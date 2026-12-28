// SPDX-License-Identifier: MPL-2.0
// P15a: EVIOCGABS on a device without ABS axes must fail with EINVAL
// (kernel: dev->absinfo is NULL), unlike an ABS-capable device whose
// unadvertised axis codes read back zeroed absinfo with success.
#define _GNU_SOURCE
#include <linux/input.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <errno.h>

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: evdev_noabs_check <node>\n"); return 1; }
    int fd = open(argv[1], O_RDONLY | O_NONBLOCK);
    if (fd < 0) { printf("NOABS open-failed errno=%d\n", errno); return 1; }
    unsigned char evbits[4] = {};
    errno = 0;
    long brc = ioctl(fd, EVIOCGBIT(EV_SYN, sizeof(evbits)), evbits);
    printf("NOABS evbit_rc=%ld evbit_errno=%d has_abs=%d\n", brc, errno,
           (evbits[EV_ABS / 8] >> (EV_ABS % 8)) & 1);
    struct input_absinfo ai;
    errno = 0;
    long arc = ioctl(fd, EVIOCGABS(0), &ai);
    printf("NOABS abs0_rc=%ld abs0_errno=%d value=%d min=%d max=%d\n", arc, errno, ai.value, ai.minimum, ai.maximum);
    unsigned char keys[128] = {};
    errno = 0;
    long krc = ioctl(fd, EVIOCGKEY(sizeof(keys)), keys);
    printf("NOABS key_rc=%ld key_errno=%d\n", krc, errno);
    close(fd);
    return 0;
}

// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// P5 stage-1 consumer probe: open a fixed persistent path (through the
// preload), query its evdev capability, print it and exit.  Used to verify
// that a consumer can open a persistent logical device and read its
// capability information with NO producer attached.
//
//   LD_PRELOAD=.../libvinput-preload.so VINPUT_MODE=virtual
//     VINPUT_ROLE=consumer ./persist_probe /dev/input/vinput-keyboard
//
// Exit: 0 on success, 1 on open/ioctl failure.

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

static void print_bits(const char *label, const unsigned long *bits, int max) {
    printf("%s=", label);
    int first = 1;
    for (int i = 0; i < max; i++) {
        if (bits[i / (8 * sizeof(unsigned long))] & (1UL << (i % (8 * sizeof(unsigned long))))) {
            printf("%s%d", first ? "" : ",", i);
            first = 0;
        }
    }
    printf("\n");
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 2) {
        fprintf(stderr, "usage: %s NODE\n", argv[0]);
        return 1;
    }
    int fd = open(argv[1], O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", argv[1], strerror(errno));
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) == 0)
        printf("rdev=%u:%u\n", major(st.st_rdev), minor(st.st_rdev));
    char name[128] = {0};
    if (ioctl(fd, EVIOCGNAME(sizeof(name)), name) < 0) {
        fprintf(stderr, "EVIOCGNAME: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    struct input_id id;
    if (ioctl(fd, EVIOCGID, &id) < 0) {
        fprintf(stderr, "EVIOCGID: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("name=%s bustype=0x%04x vendor=0x%04x product=0x%04x version=0x%04x\n",
           name, id.bustype, id.vendor, id.product, id.version);

    unsigned long evbits[1] = {0};
    if (ioctl(fd, EVIOCGBIT(0, sizeof(evbits)), evbits) >= 0)
        print_bits("ev", evbits, EV_MAX + 1);

    unsigned long keybits[KEY_MAX / (8 * sizeof(unsigned long)) + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keybits)), keybits) >= 0)
        print_bits("keys", keybits, KEY_MAX + 1);

    unsigned long relbits[REL_MAX / (8 * sizeof(unsigned long)) + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_REL, sizeof(relbits)), relbits) >= 0)
        print_bits("rel", relbits, REL_MAX + 1);

    unsigned long absbits[ABS_MAX / (8 * sizeof(unsigned long)) + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_ABS, sizeof(absbits)), absbits) >= 0)
        print_bits("abs", absbits, ABS_MAX + 1);

    close(fd);
    return 0;
}
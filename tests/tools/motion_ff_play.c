/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 2 regression: issue an FF_RUMBLE roundtrip on the motion gamepad.
 *
 * Finds the virtual gamepad that advertises FF (EVIOCGEFFECTS > 0) and is the
 * motion producer's gamepad (name contains "Motion"), then upload/play/stop/
 * erase.  The producer (VINPUT_FF_FEEDBACK=1) prints the feedback it receives.
 */
#define _GNU_SOURCE
#include <linux/input.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>

int main(int argc, char **argv) {
    const char *want = (argc > 1) ? argv[1] : "Motion";
    int fd = -1;
    for (int i = 1000; i <= 1030; i += 2) {
        char p[64];
        snprintf(p, sizeof(p), "/dev/input/event%d", i);
        int f = open(p, O_RDWR);
        if (f < 0) continue;
        int eff = 0;
        char name[80] = { 0 };
        ioctl(f, EVIOCGNAME(sizeof(name)), name);
        if (ioctl(f, EVIOCGEFFECTS, &eff) == 0 && eff > 0 && strstr(name, want)) {
            fd = f;
            break;
        }
        close(f);
    }
    if (fd < 0) { fprintf(stderr, "no gamepad with FF matching '%s'\n", want); return 1; }

    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = -1;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 24576;
    fx.u.rumble.weak_magnitude = 4096;
    fx.replay.length = 100;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) { perror("EVIOCSFF"); return 1; }

    struct input_event play;
    memset(&play, 0, sizeof(play));
    play.type = EV_FF;
    play.code = (uint16_t)fx.id;
    play.value = 1;
    if (write(fd, &play, sizeof(play)) != (ssize_t)sizeof(play)) { perror("play"); return 1; }
    usleep(50000);
    play.value = 0;
    if (write(fd, &play, sizeof(play)) != (ssize_t)sizeof(play)) { perror("stop"); return 1; }
    ioctl(fd, EVIOCRMFF, fx.id);
    close(fd);
    printf("ff play ok\n");
    return 0;
}
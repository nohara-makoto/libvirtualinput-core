// SPDX-License-Identifier: MPL-2.0
// P15 SDL2 state sampler: opens the PS controller, enables sensors, then
// prints SDLSAMPLE lines (mono-ms timestamp, axes, button bitmask, gyro,
// accel, touchpad finger count) every 50 ms for ~8 s while the creator
// probe drives neutral -> state1 -> motion/touch -> neutral.
// Usage: sdl_state_check <go-file> <go2-file> [duration-ms]
#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>

static long long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void touch_file(const char *path) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) close(fd);
}

int main(int argc, char **argv) {
    const char *gofile = argc > 1 ? argv[1] : NULL;
    const char *go2file = argc > 2 ? argv[2] : NULL;
    int duration_ms = argc > 3 ? atoi(argv[3]) : 8000;
    if (SDL_Init(SDL_INIT_GAMECONTROLLER | SDL_INIT_HAPTIC | SDL_INIT_SENSOR) != 0) {
        printf("SDLSAMPLE init-failed %s\n", SDL_GetError());
        return 1;
    }
    SDL_GameController *ctrl = NULL;
    for (int i = 0; i < SDL_NumJoysticks() && !ctrl; i++)
        ctrl = SDL_GameControllerOpen(i);
    if (!ctrl) {
        printf("SDLSAMPLE no-controller\n");
        touch_file("/nonexistent-probe-done");
        return 2;
    }
    {
        char guidbuf[64] = {};
        SDL_JoystickGetGUIDString(SDL_JoystickGetGUID(SDL_GameControllerGetJoystick(ctrl)), guidbuf, sizeof(guidbuf));
        printf("SDLINFO opened vendor=0x%04x product=0x%04x type=%d name=%s guid=%s\n",
               SDL_GameControllerGetVendor(ctrl), SDL_GameControllerGetProduct(ctrl),
               (int)SDL_GameControllerGetType(ctrl),
               SDL_GameControllerName(ctrl) ? SDL_GameControllerName(ctrl) : "?", guidbuf);
    }
    int en_g = SDL_GameControllerSetSensorEnabled(ctrl, SDL_SENSOR_GYRO, SDL_TRUE);
    int en_a = SDL_GameControllerSetSensorEnabled(ctrl, SDL_SENSOR_ACCEL, SDL_TRUE);
    printf("SDLINFO sensors enable_gyro=%d enable_accel=%d has_gyro=%d has_accel=%d touchpads=%d\n",
           en_g, en_a,
           SDL_GameControllerHasSensor(ctrl, SDL_SENSOR_GYRO),
           SDL_GameControllerHasSensor(ctrl, SDL_SENSOR_ACCEL),
           SDL_GameControllerGetNumTouchpads(ctrl));
    fflush(stdout);
    long long start = mono_ms();
    int sent_go = 0, sent_go2 = 0, rumbled = 0, stopped = 0;
    for (;;) {
        long long now = mono_ms();
        long long elapsed = now - start;
        if (elapsed >= duration_ms) break;
        if (!sent_go && gofile && elapsed >= 600) { touch_file(gofile); sent_go = 1; }
        if (!sent_go2 && go2file && elapsed >= 2000) { touch_file(go2file); sent_go2 = 1; }
        /* Rumble while the device is definitely alive (creator holds the
         * device well past this point); stop shortly after. */
        if (!rumbled && elapsed >= 3000) {
            int rc = SDL_GameControllerRumble(ctrl, 40000, 30000, 300);
            printf("SDLRUMBLE rc=%d err=%s\n", rc, SDL_GetError());
            fflush(stdout);
            rumbled = 1;
        }
        if (!stopped && elapsed >= 4500) {
            int rc2 = SDL_GameControllerRumble(ctrl, 0, 0, 0);
            printf("SDLRUMBLESTOP rc=%d err=%s\n", rc2, SDL_GetError());
            fflush(stdout);
            stopped = 1;
        }
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {}
        int axes[SDL_CONTROLLER_AXIS_MAX];
        unsigned buttons = 0;
        for (int a = 0; a < SDL_CONTROLLER_AXIS_MAX; a++)
            axes[a] = (int)SDL_GameControllerGetAxis(ctrl, (SDL_GameControllerAxis)a);
        for (int b = 0; b < SDL_CONTROLLER_BUTTON_MAX; b++)
            if (SDL_GameControllerGetButton(ctrl, (SDL_GameControllerButton)b))
                buttons |= (1u << b);
        float gyro[3] = {0, 0, 0}, accel[3] = {0, 0, 0};
        SDL_GameControllerGetSensorData(ctrl, SDL_SENSOR_GYRO, gyro, 3);
        SDL_GameControllerGetSensorData(ctrl, SDL_SENSOR_ACCEL, accel, 3);
        int nt = SDL_GameControllerGetNumTouchpads(ctrl);
        int nf = nt > 0 ? SDL_GameControllerGetNumTouchpadFingers(ctrl, 0) : -1;
        int tf_down = -1;
        float tf_x = 0, tf_y = 0, tf_p = 0;
        if (nt > 0 && nf > 0) {
            Uint8 d8 = 0;
            if (SDL_GameControllerGetTouchpadFinger(ctrl, 0, 0, &d8, &tf_x, &tf_y, &tf_p) == 0)
                tf_down = d8 ? 1 : 0;
        }
        printf("SDLSAMPLE t=%lld axes=%d,%d,%d,%d,%d,%d buttons=0x%x gyro=%.6f,%.6f,%.6f accel=%.6f,%.6f,%.6f touch=%d tf0=%d,%.3f,%.3f\n",
               now, axes[0], axes[1], axes[2], axes[3], axes[4], axes[5], buttons,
               gyro[0], gyro[1], gyro[2], accel[0], accel[1], accel[2], nf, tf_down, tf_x, tf_y);
        fflush(stdout);
        usleep(50 * 1000);
    }
    SDL_GameControllerClose(ctrl);
    SDL_Quit();
    return 0;
}

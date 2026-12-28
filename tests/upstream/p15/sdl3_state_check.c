// SPDX-License-Identifier: MPL-2.0
// P15 SDL3 state sampler (companion to sdl_state_check.c for SDL2).
// Usage: sdl3_state_check <go-file> <go2-file> [duration-ms]
#include <SDL3/SDL.h>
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
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD | SDL_INIT_SENSOR)) {
        printf("SDLSAMPLE init-failed %s\n", SDL_GetError());
        return 1;
    }
    int count = 0;
    SDL_JoystickID *ids = SDL_GetGamepads(&count);
    SDL_Gamepad *pad = NULL;
    for (int i = 0; i < count && !pad; i++)
        pad = SDL_OpenGamepad(ids[i]);
    if (!pad) {
        printf("SDLSAMPLE no-controller\n");
        return 2;
    }
    {
        SDL_GUID guid = SDL_GetJoystickGUIDForID(SDL_GetGamepadID(pad));
        char guidbuf[64] = {};
        SDL_GUIDToString(guid, guidbuf, sizeof(guidbuf));
        printf("SDLINFO opened vendor=0x%04x product=0x%04x type=%d name=%s guid=%s\n",
               SDL_GetGamepadVendor(pad), SDL_GetGamepadProduct(pad),
               (int)SDL_GetGamepadType(pad),
               SDL_GetGamepadName(pad) ? SDL_GetGamepadName(pad) : "?", guidbuf);
    }
    bool en_g = SDL_SetGamepadSensorEnabled(pad, SDL_SENSOR_GYRO, true);
    bool en_a = SDL_SetGamepadSensorEnabled(pad, SDL_SENSOR_ACCEL, true);
    printf("SDLINFO sensors enable_gyro=%d enable_accel=%d rate_gyro=%.3f rate_accel=%.3f touchpads=%d\n",
           en_g, en_a,
           SDL_GetGamepadSensorDataRate(pad, SDL_SENSOR_GYRO),
           SDL_GetGamepadSensorDataRate(pad, SDL_SENSOR_ACCEL),
           SDL_GetNumGamepadTouchpads(pad));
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
            bool rc = SDL_RumbleGamepad(pad, 40000, 30000, 300);
            printf("SDLRUMBLE rc=%d err=%s\n", rc ? 1 : 0, SDL_GetError());
            fflush(stdout);
            rumbled = 1;
        }
        if (!stopped && elapsed >= 4500) {
            bool rc2 = SDL_RumbleGamepad(pad, 0, 0, 0);
            printf("SDLRUMBLESTOP rc=%d err=%s\n", rc2 ? 1 : 0, SDL_GetError());
            fflush(stdout);
            stopped = 1;
        }
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {}
        int axes[SDL_GAMEPAD_AXIS_COUNT];
        unsigned buttons = 0;
        for (int a = 0; a < SDL_GAMEPAD_AXIS_COUNT; a++)
            axes[a] = (int)SDL_GetGamepadAxis(pad, (SDL_GamepadAxis)a);
        for (int b = 0; b < SDL_GAMEPAD_BUTTON_COUNT; b++)
            if (SDL_GetGamepadButton(pad, (SDL_GamepadButton)b))
                buttons |= (1u << b);
        float gyro[3] = {0, 0, 0}, accel[3] = {0, 0, 0};
        SDL_GetGamepadSensorData(pad, SDL_SENSOR_GYRO, gyro, 3);
        SDL_GetGamepadSensorData(pad, SDL_SENSOR_ACCEL, accel, 3);
        int nt = SDL_GetNumGamepadTouchpads(pad);
        int nf = nt > 0 ? SDL_GetNumGamepadTouchpadFingers(pad, 0) : -1;
        int tf_down = -1;
        float tf_x = 0, tf_y = 0, tf_p = 0;
        if (nt > 0 && nf > 0) {
            bool db = false;
            if (SDL_GetGamepadTouchpadFinger(pad, 0, 0, &db, &tf_x, &tf_y, &tf_p))
                tf_down = db ? 1 : 0;
        }
        printf("SDLSAMPLE t=%lld axes=%d,%d,%d,%d,%d,%d buttons=0x%x gyro=%.6f,%.6f,%.6f accel=%.6f,%.6f,%.6f touch=%d tf0=%d,%.3f,%.3f\n",
               now, axes[0], axes[1], axes[2], axes[3], axes[4], axes[5], buttons,
               gyro[0], gyro[1], gyro[2], accel[0], accel[1], accel[2], nf, tf_down, tf_x, tf_y);
        fflush(stdout);
        usleep(50 * 1000);
    }
    SDL_CloseGamepad(pad);
    SDL_Quit();
    return 0;
}

// SPDX-License-Identifier: MPL-2.0
/* SDL2 gamepad enumeration probe (test-only).
 *
 * Prints the SDL version, joystick/controller count and names, and exits:
 *   0  a gamepad (or an accelerometer-capable controller) is visible
 *   2  no gamepad/accelerometer is visible
 * With "retry N", polls for up to N seconds and exits 0 as soon as a
 * gamepad/accelerometer appears; useful for SDL-init-before-hotplug.
 * "expect N" requires at least N gamepads/controllers.
 * hidapi0/hidapi1 set SDL_HINT_JOYSTICK_HIDAPI before SDL_Init.
 */
#include <SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int has_gamepad(void) {
    int n = SDL_NumJoysticks();
    for (int i = 0; i < n; i++) {
        SDL_GameController *c = SDL_GameControllerOpen(i);
        if (c) {
            int accel = SDL_GameControllerHasSensor(c, SDL_SENSOR_ACCEL);
            SDL_GameControllerClose(c);
            if (accel) return 1;
        }
    }
    return 0;
}

static void dump(void) {
    int n = SDL_NumJoysticks();
    fprintf(stderr, "SDL_ENUM version=%d.%d.%d count=%d\n",
            SDL_MAJOR_VERSION, SDL_MINOR_VERSION, SDL_PATCHLEVEL, n);
    for (int i = 0; i < n; i++) {
        SDL_Joystick *j = SDL_JoystickOpen(i);
        if (j) {
            const char *name = SDL_JoystickName(j) ? SDL_JoystickName(j) : "?";
            fprintf(stderr, "SDL_ENUM joy[%d]=%s\n", i, name);
            SDL_JoystickClose(j);
        }
        const char *cn = SDL_GameControllerNameForIndex(i);
        if (cn) fprintf(stderr, "SDL_ENUM ctrl[%d]=%s\n", i, cn);
    }
}

int main(int argc, char **argv) {
    int retry = 0;
    int expect = -1;
    int watch = 0;
    const char *hidapi = NULL;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "hidapi0")) hidapi = "0";
        else if (!strcmp(argv[i], "hidapi1")) hidapi = "1";
        else if (!strcmp(argv[i], "retry") && i + 1 < argc) retry = atoi(argv[++i]);
        else if (!strcmp(argv[i], "watch") && i + 1 < argc) { retry = atoi(argv[++i]); watch = 1; }
        else if (!strcmp(argv[i], "expect") && i + 1 < argc) expect = atoi(argv[++i]);
    }
    if (hidapi) SDL_SetHint(SDL_HINT_JOYSTICK_HIDAPI, hidapi);
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_ENUM SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int deadline = retry > 0 ? retry * 1000 : 0;
    int waited = 0;
    for (;;) {
        dump();
        int n = SDL_NumJoysticks();
        int ok = has_gamepad();
        if (!watch) {
            if (expect >= 0) {
                if (n >= expect) { SDL_Quit(); return 0; }
            } else if (ok) {
                SDL_Quit();
                return 0;
            }
            if (deadline == 0) { SDL_Quit(); return 2; }
            if (waited >= deadline) { SDL_Quit(); return 2; }
        } else if (waited >= deadline) {
            SDL_Quit();
            return 0;
        }
        SDL_JoystickUpdate();
        usleep(200 * 1000);
        waited += 200;
    }
}
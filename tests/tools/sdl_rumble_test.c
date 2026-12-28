/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3f: call the SDL standard rumble API on the Switch Pro gamepad.
 *
 * SDL rumble -> FF_RUMBLE -> vinputd -> formal UHID_OUTPUT 0x10 -> the
 * unmodified libvirtualhid adapter's feedback callback.
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <stdio.h>
#include <string.h>

int main(void) {
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = SDL_NumJoysticks();
    SDL_GameController *g = NULL;
    for (int i = 0; i < n; i++) {
        SDL_GameController *c = SDL_GameControllerOpen(i);
        if (!c) continue;
        const char *nm = SDL_GameControllerNameForIndex(i);
        if (nm && (strstr(nm, "Switch Pro") || strstr(nm, "Pro Controller"))) { g = c; break; }
        SDL_GameControllerClose(c);
    }
    if (!g) {
        for (int i = 0; i < n; i++) {
            SDL_GameController *c = SDL_GameControllerOpen(i);
            if (!c) continue;
            if (SDL_GameControllerHasSensor(c, SDL_SENSOR_ACCEL)) { g = c; break; }
            SDL_GameControllerClose(c);
        }
    }
    if (!g) { fprintf(stderr, "no gamepad\n"); return 2; }

    if (SDL_GameControllerRumble(g, 0x6000, 0x1000, 200) != 0) {
        fprintf(stderr, "rumble: %s\n", SDL_GetError());
        return 3;
    }
    SDL_Delay(300);
    SDL_GameControllerClose(g);
    SDL_Quit();
    printf("rumble ok\n");
    return 0;
}
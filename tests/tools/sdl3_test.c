/* SPDX-License-Identifier: MPL-2.0 */
/* P2/P9: SDL3 enumeration and input on the virtual pad.
 *
 * Inspects EVERY joystick (SDL_GetJoysticks), distinguishes mapped gamepads
 * (SDL_IsGamepad) from other joysticks, and does not require any device name.
 */
#define _GNU_SOURCE
#include <SDL3/SDL.h>

#include <stdio.h>
#include <string.h>

int main(void) {
    if (!SDL_Init(SDL_INIT_GAMEPAD)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = 0;
    SDL_JoystickID *ids = SDL_GetJoysticks(&n);
    printf("joysticks=%d\n", n);

    int gamepads = 0, other = 0, first_pad = -1;
    for (int i = 0; i < n; i++) {
        SDL_JoystickID id = ids[i];
        const char *name = SDL_GetJoystickNameForID(id);
        printf("pad %d id=%d name=%s is_gamepad=%d\n", i, id, name ? name : "(null)",
               SDL_IsGamepad(id) ? 1 : 0);
        if (SDL_IsGamepad(id)) {
            gamepads++;
            if (first_pad < 0) first_pad = id;
        } else {
            other++;
        }
    }
    SDL_free(ids);

    if (first_pad < 0) {
        fprintf(stderr, "no gamepad enumerated\n");
        return 1;
    }
    if (other > 0) {
        fprintf(stderr, "%d non-gamepad joystick(s) enumerated\n", other);
        return 1;
    }

    SDL_Gamepad *g = SDL_OpenGamepad(first_pad);
    if (!g) {
        fprintf(stderr, "gamepad open: %s\n", SDL_GetError());
        return 1;
    }
    for (int k = 0; k < 6; k++) {
        SDL_Delay(50);
        if (k < 3)
            printf("  south=%d lefty=%d\n",
                   SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_SOUTH),
                   SDL_GetGamepadAxis(g, SDL_GAMEPAD_AXIS_LEFTY));
    }
    SDL_CloseGamepad(g);
    SDL_Quit();
    printf("sdl3 ok\n");
    return 0;
}
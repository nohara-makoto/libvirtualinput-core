/* SPDX-License-Identifier: MPL-2.0 */
/* P2/P9: SDL2 enumeration and input on the virtual pad.
 *
 * Inspects EVERY joystick (never breaks on the first), distinguishes real
 * gamepads (SDL_IsGameController) from other joysticks, and does not require
 * any device name.  The input check drives the first GameController.
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <stdio.h>
#include <string.h>

static int find_gamepad(void) {
    int n = SDL_NumJoysticks();
    for (int i = 0; i < n; i++)
        if (SDL_IsGameController(i)) return i;
    return -1;
}

int main(void) {
    if (SDL_Init(SDL_INIT_JOYSTICK) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = SDL_NumJoysticks();
    printf("joysticks=%d\n", n);

    int gamepads = 0, other = 0;
    for (int i = 0; i < n; i++) {
        SDL_Joystick *j = SDL_JoystickOpen(i);
        const char *name = SDL_JoystickNameForIndex(i);
        printf("pad %d name=%s is_gamecontroller=%d", i, name ? name : "(null)",
               SDL_IsGameController(i) ? 1 : 0);
        if (!j) {
            printf(" open=FAIL error=%s\n", SDL_GetError());
        } else {
            printf(" buttons=%d axes=%d hats=%d\n", SDL_JoystickNumButtons(j),
                   SDL_JoystickNumAxes(j), SDL_JoystickNumHats(j));
            SDL_JoystickClose(j);
        }
        if (SDL_IsGameController(i)) gamepads++;
        else other++;
    }

    int gi = find_gamepad();
    if (gi < 0) {
        fprintf(stderr, "no gamecontroller enumerated\n");
        return 1;
    }
    /* A non-gamepad joystick in the list indicates a misclassified device. */
    if (other > 0) {
        fprintf(stderr, "%d non-gamepad joystick(s) enumerated\n", other);
        return 1;
    }

    SDL_GameController *g = SDL_GameControllerOpen(gi);
    if (!g) {
        fprintf(stderr, "gamecontroller open: %s\n", SDL_GetError());
        return 1;
    }
    for (int k = 0; k < 8; k++) {
        SDL_Delay(50);
        if (k < 4)
            printf("  A=%d leftY=%d\n",
                   SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_A),
                   SDL_GameControllerGetAxis(g, SDL_CONTROLLER_AXIS_LEFTY));
    }
    SDL_GameControllerClose(g);
    SDL_Quit();
    printf("sdl ok\n");
    return 0;
}
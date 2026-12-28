/* SPDX-License-Identifier: MPL-2.0
 * E2E-5 Phase A: log SDL controller events (button/axis/device) for a
 * fixed duration so client-side recognition can be distinguished from
 * Moonlight-internal forwarding. Usage: sdl_event_log [seconds] [pad_index]
 */
#include <SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    int secs = argc > 1 ? atoi(argv[1]) : 15;
    int want = argc > 2 ? atoi(argv[2]) : -1; /* -1 = all */
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError()); return 1;
    }
    printf("numjoysticks=%d\n", SDL_NumJoysticks()); fflush(stdout);
    for (int i = 0; i < SDL_NumJoysticks(); i++) {
        printf("joy[%d] isgc=%d name=%s\n", i, SDL_IsGameController(i),
               SDL_JoystickNameForIndex(i)); fflush(stdout);
    }
    /* Open every gamecontroller up front (like Moonlight does on
     * DEVICEADDED): SDL only generates CONTROLLERBUTTON/AXIS events
     * for opened controllers. */
    SDL_GameController *held[16]; int nheld = 0;
    for (int i = 0; i < SDL_NumJoysticks() && nheld < 16; i++) {
        if (SDL_IsGameController(i)) {
            held[nheld] = SDL_GameControllerOpen(i);
            if (held[nheld]) nheld++;
        }
    }
    printf("opened_controllers=%d\n", nheld); fflush(stdout);
    Uint32 start = SDL_GetTicks();
    long btn_down = 0, btn_up = 0, axis_ev = 0;
    while ((int)((SDL_GetTicks() - start) / 1000) < secs) {
        SDL_Event e;
        if (!SDL_WaitEventTimeout(&e, 100)) continue;
        const char *which = "";
        long *cnt = NULL;
        switch (e.type) {
        case SDL_CONTROLLERDEVICEADDED:
            printf("DEVICEADDED which=%d\n", e.cdevice.which); cnt = NULL; break;
        case SDL_CONTROLLERDEVICEREMOVED:
            printf("DEVICEREMOVED which=%d\n", e.cdevice.which); break;
        case SDL_CONTROLLERBUTTONDOWN:
            printf("BTNDOWN which=%d button=%d\n", e.cbutton.which, e.cbutton.button);
            cnt = &btn_down; break;
        case SDL_CONTROLLERBUTTONUP:
            printf("BTNUP which=%d button=%d\n", e.cbutton.which, e.cbutton.button);
            cnt = &btn_up; break;
        case SDL_CONTROLLERAXISMOTION:
            if (e.caxis.value != 0)
                printf("AXIS which=%d axis=%d value=%d\n", e.caxis.which, e.caxis.axis, e.caxis.value);
            cnt = &axis_ev; break;
        default: break;
        }
        (void)which; if (cnt) (*cnt)++;
        fflush(stdout);
    }
    /* also dump current polled state of each opened-by-index controller */
    for (int i = 0; i < SDL_NumJoysticks(); i++) {
        if (!SDL_IsGameController(i)) continue;
        SDL_GameController *g = SDL_GameControllerOpen(i);
        if (!g) continue;
        if (want < 0 || i == want)
            printf("POLL joy=%d A=%d B=%d X=%d Y=%d LX=%d\n", i,
                   SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_A),
                   SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_B),
                   SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_X),
                   SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_Y),
                   SDL_GameControllerGetAxis(g, SDL_CONTROLLER_AXIS_LEFTX));
        SDL_GameControllerClose(g);
    }
    printf("SUMMARY btn_down=%ld btn_up=%ld axis_events=%ld\n", btn_down, btn_up, axis_ev);
    SDL_Quit();
    return 0;
}

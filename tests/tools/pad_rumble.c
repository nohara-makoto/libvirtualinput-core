/* SPDX-License-Identifier: MPL-2.0
 * E2E-6: trigger rumble on an SDL gamecontroller by index (replaces
 * fragile GUI clicks). Usage: pad_rumble <index> <strong> <weak> <ms>
 * Prints RUMBLE_RC and exits 0 on success.
 */
#include <SDL.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: pad_rumble <index> <strong> <weak> [ms]\n"); return 2; }
    int idx = atoi(argv[1]);
    unsigned strong = (unsigned)atoi(argv[2]);
    unsigned weak = (unsigned)atoi(argv[3]);
    unsigned ms = argc > 4 ? (unsigned)atoi(argv[4]) : 2000;
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        printf("RUMBLE_RC=-1 init=%s\n", SDL_GetError()); return 1;
    }
    if (idx < 0 || idx >= SDL_NumJoysticks() || !SDL_IsGameController(idx)) {
        printf("RUMBLE_RC=-2 not_gamecontroller idx=%d n=%d\n", idx, SDL_NumJoysticks()); return 1;
    }
    SDL_GameController *g = SDL_GameControllerOpen(idx);
    if (!g) { printf("RUMBLE_RC=-3 open=%s\n", SDL_GetError()); return 1; }
    int rc = SDL_GameControllerRumble(g, (Uint16)strong, (Uint16)weak, ms);
    printf("RUMBLE_RC=%d idx=%d strong=%u weak=%u\n", rc, idx, strong, weak);
    SDL_GameControllerClose(g);
    SDL_Quit();
    return rc == 0 ? 0 : 1;
}

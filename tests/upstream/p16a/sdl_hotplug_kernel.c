// SPDX-License-Identifier: MPL-2.0
// P16a: minimal SDL2 hotplug observer for a kernel UHID device that
// appears after SDL initialization. Prints count changes and, once a
// controller is present for a short settle, its axes summary.
#include <SDL2/SDL.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    if (SDL_Init(SDL_INIT_GAMECONTROLLER | SDL_INIT_SENSOR) != 0) {
        printf("HOTPLUG init-failed %s\n", SDL_GetError());
        return 1;
    }
    int last = -1;
    long long start = SDL_GetTicks();
    long long present_since = 0;
    while (SDL_GetTicks() - start < 30000) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            if (ev.type == SDL_CONTROLLERDEVICEADDED)
                printf("HOTPLUG added which=%d t=%lld\n", (int)ev.cdevice.which, SDL_GetTicks());
            if (ev.type == SDL_CONTROLLERDEVICEREMOVED)
                printf("HOTPLUG removed which=%d t=%lld\n", (int)ev.cdevice.which, SDL_GetTicks());
        }
        int n = SDL_NumJoysticks();
        if (n != last) {
            printf("HOTPLUG count=%d t=%lld\n", n, SDL_GetTicks());
            fflush(stdout);
            last = n;
        }
        if (n > 0) {
            if (!present_since) present_since = SDL_GetTicks();
            if (SDL_GetTicks() - present_since > 2000) break;
        } else {
            present_since = 0;
        }
        SDL_Delay(50);
    }
    int n = SDL_NumJoysticks();
    printf("HOTPLUG final count=%d\n", n);
    for (int i = 0; i < n; i++) {
        SDL_GameController *c = SDL_GameControllerOpen(i);
        if (!c) continue;
        printf("HOTPLUG open[%d] name=%s vendor=0x%04x product=0x%04x type=%d axes0=%d axes1=%d sensors_has=%d touchpads=%d\n",
               i, SDL_GameControllerNameForIndex(i) ? SDL_GameControllerNameForIndex(i) : "?",
               SDL_GameControllerGetVendor(c), SDL_GameControllerGetProduct(c),
               (int)SDL_GameControllerGetType(c),
               (int)SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_LEFTX),
               (int)SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_LEFTY),
               SDL_GameControllerHasSensor(c, SDL_SENSOR_GYRO),
               SDL_GameControllerGetNumTouchpads(c));
        char guid[64] = {};
        SDL_JoystickGetGUIDString(SDL_JoystickGetGUID(SDL_GameControllerGetJoystick(c)), guid, sizeof(guid));
        printf("HOTPLUG guid=%s\n", guid);
        int rc = SDL_GameControllerRumble(c, 40000, 30000, 200);
        printf("HOTPLUG rumble rc=%d err=%s\n", rc, SDL_GetError());
        SDL_GameControllerClose(c);
    }
    SDL_Quit();
    return n > 0 ? 0 : 2;
}

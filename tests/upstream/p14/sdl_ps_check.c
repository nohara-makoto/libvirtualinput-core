// SPDX-License-Identifier: MPL-2.0
// P14f SDL2 gamepad check: enumerate controllers, open the first
// PlayStation-style one, print axes/buttons/sensors/touchpad, and issue
// SDL_GameControllerRumble so the Sunshine feedback queue can be observed
// by the orchestrating script. Prints SDLCHECK lines.
#include <SDL2/SDL.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    if (SDL_Init(SDL_INIT_GAMECONTROLLER | SDL_INIT_HAPTIC | SDL_INIT_SENSOR) != 0) {
        printf("SDLCHECK init-failed %s\n", SDL_GetError());
        return 1;
    }
    int count = SDL_NumJoysticks();
    printf("SDLCHECK num_joysticks=%d\n", count);
    SDL_GameController *ctrl = NULL;
    for (int i = 0; i < count; i++) {
        printf("SDLCHECK device[%d] name=%s\n", i, SDL_JoystickNameForIndex(i) ? SDL_JoystickNameForIndex(i) : "?");
        if (!ctrl) {
            ctrl = SDL_GameControllerOpen(i);
            if (ctrl) {
                printf("SDLCHECK opened index=%d type=%d vendor=0x%04x product=0x%04x\n", i,
                       (int)SDL_GameControllerGetType(ctrl),
                       SDL_GameControllerGetVendor(ctrl), SDL_GameControllerGetProduct(ctrl));
            }
        }
    }
    if (!ctrl) {
        printf("SDLCHECK no-controller-opened\n");
        return 2;
    }
    SDL_Event ev;
    for (int frame = 0; frame < 5; frame++) {
        while (SDL_PollEvent(&ev)) {
            if (ev.type == SDL_CONTROLLERBUTTONDOWN || ev.type == SDL_CONTROLLERBUTTONUP)
                printf("SDLCHECK button event button=%d down=%d\n", ev.cbutton.button, ev.cbutton.state == SDL_PRESSED);
        }
        SDL_Delay(50);
    }
    for (int axis = 0; axis < SDL_CONTROLLER_AXIS_MAX; axis++) {
        printf("SDLCHECK axis %d (%s) = %d\n", axis, SDL_GameControllerGetStringForAxis((SDL_GameControllerAxis)axis),
               (int)SDL_GameControllerGetAxis(ctrl, (SDL_GameControllerAxis)axis));
    }
    for (int btn = 0; btn < SDL_CONTROLLER_BUTTON_MAX; btn++) {
        if (SDL_GameControllerGetButton(ctrl, (SDL_GameControllerButton)btn))
            printf("SDLCHECK button %d (%s) pressed\n", btn, SDL_GameControllerGetStringForButton((SDL_GameControllerButton)btn));
    }
    const int sensor_types[] = {SDL_SENSOR_GYRO, SDL_SENSOR_ACCEL};
    for (int st = 0; st < 2; st++) {
        int has = SDL_GameControllerHasSensor(ctrl, sensor_types[st]);
        printf("SDLCHECK sensor %d has=%d\n", sensor_types[st], has);
        if (has) {
            float data[3] = {0, 0, 0};
            int rc = SDL_GameControllerGetSensorData(ctrl, sensor_types[st], data, 3);
            printf("SDLCHECK sensor %d rc=%d data=%f,%f,%f\n", sensor_types[st], rc, data[0], data[1], data[2]);
        }
    }
    int ntouch = SDL_GameControllerGetNumTouchpads(ctrl);
    printf("SDLCHECK touchpads=%d\n", ntouch);
    for (int t = 0; t < ntouch; t++) {
        int nf = SDL_GameControllerGetNumTouchpadFingers(ctrl, t);
        printf("SDLCHECK touchpad %d fingers=%d\n", t, nf);
        for (int f = 0; f < nf; f++) {
            Uint8 down = 0;
            float x = 0, y = 0, pressure = 0;
            int rc = SDL_GameControllerGetTouchpadFinger(ctrl, t, f, &down, &x, &y, &pressure);
            printf("SDLCHECK touchpad %d finger %d rc=%d down=%d x=%f y=%f p=%f\n", t, f, rc, (int)down, x, y, pressure);
        }
    }
    int rc = SDL_GameControllerRumble(ctrl, 40000, 30000, 600);
    printf("SDLCHECK rumble rc=%d err=%s\n", rc, SDL_GetError());
    SDL_Delay(800);
    SDL_GameControllerClose(ctrl);
    SDL_Quit();
    return rc == 0 ? 0 : 3;
}

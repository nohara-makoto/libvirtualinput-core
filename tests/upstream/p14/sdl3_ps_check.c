// SPDX-License-Identifier: MPL-2.0
// P14f SDL3 gamepad check (companion to sdl_ps_check.c for SDL2).
#include <SDL3/SDL.h>
#include <stdio.h>

int main(void) {
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD | SDL_INIT_SENSOR)) {
        printf("SDL3CHECK init-failed %s\n", SDL_GetError());
        return 1;
    }
    int count = 0;
    SDL_JoystickID *ids = SDL_GetGamepads(&count);
    printf("SDL3CHECK num_gamepads=%d\n", count);
    SDL_Gamepad *pad = NULL;
    for (int i = 0; i < count; i++) {
        printf("SDL3CHECK device[%d] id=%u name=%s path=%s\n", i, (unsigned)ids[i],
               SDL_GetGamepadNameForID(ids[i]) ? SDL_GetGamepadNameForID(ids[i]) : "?",
               SDL_GetGamepadPathForID(ids[i]) ? SDL_GetGamepadPathForID(ids[i]) : "?");
        if (!pad) {
            pad = SDL_OpenGamepad(ids[i]);
            if (pad) {
                printf("SDL3CHECK opened id=%u type=%d vendor=0x%04x product=0x%04x\n",
                       (unsigned)ids[i], (int)SDL_GetGamepadType(pad),
                       SDL_GetGamepadVendor(pad), SDL_GetGamepadProduct(pad));
            }
        }
    }
    if (!pad) {
        printf("SDL3CHECK no-controller-opened\n");
        return 2;
    }
    for (int axis = 0; axis < SDL_GAMEPAD_AXIS_COUNT; axis++) {
        printf("SDL3CHECK axis %d (%s) = %d\n", axis, SDL_GetGamepadStringForAxis((SDL_GamepadAxis)axis),
               (int)SDL_GetGamepadAxis(pad, (SDL_GamepadAxis)axis));
    }
    const SDL_SensorType sensors[] = {SDL_SENSOR_GYRO, SDL_SENSOR_ACCEL};
    for (int st = 0; st < 2; st++) {
        int has = SDL_GetGamepadSensorDataRate(pad, sensors[st]) > 0 ? 1 : 0;
        printf("SDL3CHECK sensor %d has=%d\n", (int)sensors[st], has);
        if (has) {
            float data[3] = {0, 0, 0};
            SDL_GetGamepadSensorData(pad, sensors[st], data, 3);
            printf("SDL3CHECK sensor %d data=%f,%f,%f\n", (int)sensors[st], data[0], data[1], data[2]);
        }
    }
    printf("SDL3CHECK touchpads=%d\n", SDL_GetNumGamepadTouchpads(pad));
    int rc = SDL_RumbleGamepad(pad, 40000, 30000, 600);
    printf("SDL3CHECK rumble rc=%d err=%s\n", rc, SDL_GetError());
    SDL_Delay(800);
    SDL_CloseGamepad(pad);
    SDL_Quit();
    return rc ? 0 : 3;
}

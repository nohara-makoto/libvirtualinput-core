/* SPDX-License-Identifier: MPL-2.0
 * Minimal Win32 XInput probe for Wine testing (WINE-1).
 * Polls XInputGetState for a few seconds, prints button/axis snapshots
 * on change, pulses rumble twice, prints a summary line. No game assets.
 */
#include <windows.h>
#include <xinput.h>
#include <stdio.h>
#include <string.h>

static void fmt_state(const XINPUT_STATE *s, char *buf, size_t n) {
    snprintf(buf, n, "buttons=0x%04x lx=%d ly=%d rx=%d ry=%d lt=%u rt=%u",
             s->Gamepad.wButtons,
             s->Gamepad.sThumbLX, s->Gamepad.sThumbLY,
             s->Gamepad.sThumbRX, s->Gamepad.sThumbRY,
             s->Gamepad.bLeftTrigger, s->Gamepad.bRightTrigger);
}

int main(void) {
    DWORD connected_at = 0;
    char prev[256] = "";
    int polls = 0, changes = 0, rumble_ok = 0;
    DWORD t0 = GetTickCount();
    int rumbling = 0;
    while (GetTickCount() - t0 < 12000) {
        XINPUT_STATE st;
        DWORD rc = XInputGetState(0, &st);
        if (rc == ERROR_SUCCESS) {
            if (!connected_at) connected_at = GetTickCount();
            polls++;
            char cur[256];
            fmt_state(&st, cur, sizeof(cur));
            if (strcmp(cur, prev) != 0) {
                printf("XI %s\n", cur);
                fflush(stdout);
                if (prev[0]) changes++;
                strncpy(prev, cur, sizeof(prev) - 1);
            }
            DWORD el = GetTickCount() - t0;
            if (!rumbling && el > 3000 && el < 3500) {
                XINPUT_VIBRATION vib;
                vib.wLeftMotorSpeed = 40000;
                vib.wRightMotorSpeed = 12345;
                if (XInputSetState(0, &vib) == ERROR_SUCCESS) {
                    rumble_ok = 1;
                    printf("XI_RUMBLE_SENT strong=40000 weak=12345\n");
                    fflush(stdout);
                }
                rumbling = 1;
            }
        }
        Sleep(50);
    }
    printf("XI_SUMMARY connected=%d polls=%d changes=%d rumble_ok=%d\n",
           connected_at ? 1 : 0, polls, changes, rumble_ok);
    return connected_at && polls > 10 ? 0 : 3;
}

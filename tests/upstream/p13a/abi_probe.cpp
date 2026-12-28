// SPDX-License-Identifier: MPL-2.0
// P13a: print GamepadOutput ABI facts (sizeof, alignof, offsetof).
#include <libvirtualhid/types.hpp>

#include <cstddef>
#include <cstdio>

int main() {
  std::printf("sizeof=%zu alignof=%zu\n", sizeof(lvh::GamepadOutput), alignof(lvh::GamepadOutput));
#define P13A_OFF(field) std::printf("offsetof(%s)=%zu\n", #field, offsetof(lvh::GamepadOutput, field))
  P13A_OFF(kind);
  P13A_OFF(low_frequency_rumble);
  P13A_OFF(high_frequency_rumble);
  P13A_OFF(left_trigger_rumble);
  P13A_OFF(right_trigger_rumble);
  P13A_OFF(red);
  P13A_OFF(green);
  P13A_OFF(blue);
  P13A_OFF(adaptive_trigger_flags);
  P13A_OFF(left_trigger_effect_type);
  P13A_OFF(right_trigger_effect_type);
  P13A_OFF(left_trigger_effect);
  P13A_OFF(right_trigger_effect);
  P13A_OFF(raw_report);
  P13A_OFF(player_leds);
  P13A_OFF(flashing_player_leds);
  return 0;
}

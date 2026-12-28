// Independent comparison probe (NOT an upstream modification).
// Links against the unmodified libvirtualhid (Sunshine-bundled 53e1a949).
// Prints normalized rumble low/high AND the raw output report bytes so the
// left/right frames can be observed separately for both Switch Pro and
// Xbox360 profiles.
//
// Usage:
//   lvh_rumble_compare_probe <profile> --hold-seconds N
//     profile: "switch" (Switch Pro, UHID 0x10) or "x360" (Xbox360, PID rumble)
//
// Run:
//   c++ -std=c++23 -O2 lvh_rumble_compare_probe.cpp -I /tmp/opencode/lvh/src/include \
//       -L /tmp/opencode/lvh/build -lvirtualhid -o lvh_rumble_compare_probe
#include <chrono>
#include <cstdint>
#include <ctime>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include <libvirtualhid/libvirtualhid.hpp>

namespace {
using namespace std::chrono_literals;

// CLOCK_MONOTONIC milliseconds since boot.  The SDL timeline program logs
// the same clock, so callback times can be compared directly.
long mono_ms() {
  struct timespec ts {};
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return static_cast<long>(ts.tv_sec) * 1000L + ts.tv_nsec / 1000000L;
}

std::string hex(const std::vector<std::uint8_t> &v) {
  std::ostringstream os;
  os << std::hex << std::setfill('0');
  for (std::size_t i = 0; i < v.size(); ++i) {
    if (i) os << ' ';
    os << std::setw(2) << static_cast<unsigned>(v[i]);
  }
  return os.str();
}

std::optional<lvh::DeviceProfile> profile_for_name(std::string_view name) {
  if (name == "switch") return lvh::profiles::switch_pro();
  if (name == "x360") return lvh::profiles::xbox_360();
  return std::nullopt;
}

lvh::ClientControllerType client_type_for_profile(lvh::GamepadProfileKind kind) {
  switch (kind) {
    using enum lvh::ClientControllerType;
    using enum lvh::GamepadProfileKind;
    case xbox_360: case xbox_one: case xbox_series: return xbox;
    case dualshock4: case dualsense: return playstation;
    case switch_pro: return nintendo;
    case generic: return unknown;
  }
  return lvh::ClientControllerType::unknown;
}
}  // namespace

int main(int argc, char *argv[]) {
  auto hold_seconds = 60;
  auto profile_name = std::string_view {"switch"};
  auto index = 1;
  while (index < argc) {
    const auto argument = std::string_view {argv[index]};
    ++index;
    if (argument == "--hold-seconds" && index < argc) {
      hold_seconds = std::stoi(argv[index]);
      ++index;
    } else {
      profile_name = argument;
    }
  }

  auto profile = profile_for_name(profile_name);
  if (!profile) {
    std::cerr << "Unknown profile: " << profile_name << '\n';
    return 1;
  }

  lvh::RuntimeOptions runtime_options;
  runtime_options.backend = lvh::BackendKind::platform_default;
  auto runtime = lvh::Runtime::create(runtime_options);

  lvh::CreateGamepadOptions options;
  options.profile = *profile;
  options.metadata.global_index = 0;
  options.metadata.client_relative_index = 0;
  options.metadata.client_type = client_type_for_profile(profile->gamepad_kind);
  options.metadata.has_motion_sensors = true;
  options.metadata.has_touchpad = true;
  options.metadata.has_rgb_led = true;
  options.metadata.has_battery = true;
  options.metadata.stable_id = "compare-probe-0";

  auto created = lvh::GamepadStateAdapter::create(*runtime, options);
  if (!created) {
    std::cerr << created.status.message() << '\n';
    return 1;
  }
  auto &adapter = *created.adapter;

  adapter.set_output_callback([](const lvh::GamepadOutput &output) {
    if (output.kind == lvh::GamepadOutputKind::rumble) {
      std::cout << mono_ms() << " rumble " << output.low_frequency_rumble << ' '
                << output.high_frequency_rumble << " raw "
                << hex(output.raw_report) << '\n';
      std::cout.flush();
    }
  });

  std::cout << mono_ms() << " Holding " << profile->name << " for "
            << hold_seconds << " seconds\n";
  std::cout.flush();
  for (auto step = 0; step < hold_seconds * 5; ++step) {
    std::this_thread::sleep_for(200ms);
  }
  adapter.close();
  return 0;
}

// SPDX-License-Identifier: MPL-2.0
//
// P13a: existing API output comparison (before/after patch).
// Uses the existing public API (parse_output_reports with a switch_pro
// profile) on the P12 golden vectors, native vectors, invalid reports,
// and id 0x01 reports carrying a following subcommand (set_player_lights
// / set_home_light).
//
// The expected values are the independent fixed literals from P12
// (docs/p12-ff-caseb-proof.md). They are NOT derived from the
// per-side 4 components (band max) and NOT taken from the decoder
// under test.
//
// Build (links against a libvirtualhid):
//   c++ -std=c++23 -O2 -I<include> p13a_existing_api_compare.cpp <lib> -lpthread -o p13a_existing

#include <libvirtualhid/report.hpp>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

using namespace lvh;

namespace {

int failures = 0;

std::vector<std::uint8_t> hex(const std::string &v) {
  std::vector<std::uint8_t> out;
  for (std::size_t i = 0; i < v.size(); i += 2) {
    out.push_back(static_cast<std::uint8_t>(std::stoul(v.substr(i, 2), nullptr, 16)));
  }
  return out;
}

std::string hex_to_string(const std::vector<std::uint8_t> &v) {
  std::string s;
  char buf[4];
  for (auto b : v) {
    std::snprintf(buf, sizeof(buf), "%02x", b);
    s += buf;
  }
  return s;
}

std::vector<std::uint8_t> report10(const std::vector<std::uint8_t> &rumble8) {
  std::vector<std::uint8_t> r;
  r.push_back(0x10);
  r.push_back(0x00);
  r.insert(r.end(), rumble8.begin(), rumble8.end());
  return r;
}

struct Expected {
  int kind;
  unsigned low;
  unsigned high;
  unsigned red;
  unsigned green;
  unsigned blue;
  bool player_leds[4];
  bool flashing[4];
  std::string raw_hex;
};

struct Case {
  const char *label;
  std::vector<std::uint8_t> report;
  std::vector<Expected> expected;
};

Expected expect_rumble(unsigned low, unsigned high,
                       const std::vector<std::uint8_t> &raw) {
  Expected e{};
  e.kind = static_cast<int>(GamepadOutputKind::rumble);
  e.low = low;
  e.high = high;
  e.red = 0; e.green = 0; e.blue = 0;
  for (int i = 0; i < 4; ++i) { e.player_leds[i] = false; e.flashing[i] = false; }
  e.raw_hex = hex_to_string(raw);
  return e;
}

Expected expect_other(int kind_value, const std::vector<std::uint8_t> &raw,
                      const bool player_leds[4], const bool flashing[4],
                      unsigned red, unsigned green, unsigned blue) {
  Expected e{};
  e.kind = kind_value;
  e.low = 0; e.high = 0;
  e.red = red; e.green = green; e.blue = blue;
  for (int i = 0; i < 4; ++i) {
    if (player_leds != nullptr) { e.player_leds[i] = player_leds[i]; e.flashing[i] = flashing[i]; }
  }
  e.raw_hex = hex_to_string(raw);
  return e;
}

// Build the case list. Expected values are fixed literals (P12), not
// derived from the 4 per-side components.
std::vector<Case> build_cases() {
  std::vector<Case> cases;
  auto add = [&](const char *label, const std::vector<std::uint8_t> &report,
                 std::vector<Expected> expected) {
    Case c;
    c.label = label;
    c.report = report;
    c.expected = std::move(expected);
    cases.push_back(std::move(c));
  };

  // kernel golden 8 vectors (id 0x10). cur low/high are the fixed
  // independent values (band max of the P12 golden components).
  const char *golds[] = {
    "00c9407200014040", "0001404000c94072", "0089406200894062",
    "00c9407200894062", "0089406200c94072", "002fc04b005d4057",
    "00c1407000094042", "0001404000014040",
  };
  const unsigned cur_low[] = {65535, 65535, 32861, 65535, 65535, 20405, 60268, 0};
  const unsigned cur_high[] = {65535, 65535, 32861, 65535, 65535, 20405, 60268, 0};
  for (int i = 0; i < 8; ++i) {
    auto report = report10(hex(golds[i]));
    add("golden", report, std::vector<Expected>{expect_rumble(cur_low[i], cur_high[i], report)});
  }

  // native HD-Rumble vectors.
  {
    std::vector<std::uint8_t> r = {0x10, 0x07, 0x74, 0x1A, 0x3D, 0x59, 0x74, 0x1A, 0x3D, 0x59};
    add("native", r, std::vector<Expected>{expect_rumble(22251, 5213, r)});
  }
  {
    std::vector<std::uint8_t> r = {0x10, 0x00, 0x00, 0x1A, 0x00, 0x59, 0x00, 0x3C, 0x00, 0x45};
    add("native_asym", r, std::vector<Expected>{expect_rumble(22251, 14119, r)});
  }

  // invalid: bad report id (id 0x00).
  {
    auto r = report10(hex("00c9407200014040"));
    r[0] = 0x00;
    add("bad_id", r, std::vector<Expected>{expect_other(static_cast<int>(GamepadOutputKind::raw_report), r, nullptr, nullptr, 0, 0, 0)});
  }
  // invalid: 9-byte report.
  {
    auto r = report10(hex("00c9407200014040"));
    r.pop_back();
    add("short", r, std::vector<Expected>{expect_other(static_cast<int>(GamepadOutputKind::raw_report), r, nullptr, nullptr, 0, 0, 0)});
  }

  // id 0x01 + set_player_lights subcommand (0x30), player_lights byte 0x11.
  // Expected: rumble output (from the id 0x01 vibration area) followed by
  // player_leds output (player 1 on, flashing player 1 on).
  {
    std::vector<std::uint8_t> r;
    r.push_back(0x01); r.push_back(0x00);
    auto p = hex("00c9407200014040");
    r.insert(r.end(), p.begin(), p.end());
    r.push_back(0x30); r.push_back(0x11);
    bool leds[4] = {true, false, false, false};
    bool flash[4] = {true, false, false, false};
    std::vector<Expected> expected;
    expected.push_back(expect_rumble(65535, 65535, r));
    expected.push_back(expect_other(static_cast<int>(GamepadOutputKind::player_leds), r, leds, flash, 0, 0, 0));
    add("id01_player_lights", r, std::move(expected));
  }

  // id 0x01 + set_home_light subcommand (0x38), intensity byte 0xF0 at index 12.
  // Expected: rumble output (from the id 0x01 vibration area) followed by
  // rgb_led output (red=green=blue=255).
  {
    std::vector<std::uint8_t> r;
    r.push_back(0x01); r.push_back(0x00);
    auto p = hex("00c9407200014040");
    r.insert(r.end(), p.begin(), p.end());
    r.push_back(0x38); r.push_back(0x00); r.push_back(0xF0); r.push_back(0x00); r.push_back(0x00);
    bool leds[4] = {false, false, false, false};
    bool flash[4] = {false, false, false, false};
    std::vector<Expected> expected;
    expected.push_back(expect_rumble(65535, 65535, r));
    expected.push_back(expect_other(static_cast<int>(GamepadOutputKind::rgb_led), r, leds, flash, 255, 255, 255));
    add("id01_home_light", r, std::move(expected));
  }

  return cases;
}

void check_eq(bool cond, const char *msg, const char *detail) {
  if (!cond) {
    std::printf("FAIL: %s (%s)\n", msg, detail ? detail : "");
    ++failures;
  }
}

void check_case(const Case &c) {
  DeviceProfile profile;
  profile.gamepad_kind = GamepadProfileKind::switch_pro;
  auto outputs = lvh::reports::parse_output_reports(profile, c.report);
  std::printf("%s outputs=%zu\n", c.label, outputs.size());
  if (outputs.size() != c.expected.size()) {
    std::printf("FAIL: %s expected %zu outputs, got %zu\n",
                c.label, c.expected.size(), outputs.size());
    ++failures;
    return;
  }
  for (std::size_t i = 0; i < outputs.size(); ++i) {
    const auto &o = outputs[i];
    const auto &e = c.expected[i];
    std::printf("  [%zu] kind=%d low=%u high=%u red=%u green=%u blue=%u player_leds=", i,
                 static_cast<int>(o.kind), o.low_frequency_rumble, o.high_frequency_rumble,
                 o.red, o.green, o.blue);
    for (auto b : o.player_leds) std::printf("%d", b ? 1 : 0);
    std::printf(" flashing=");
    for (auto b : o.flashing_player_leds) std::printf("%d", b ? 1 : 0);
    std::printf(" raw=");
    for (auto b : o.raw_report) std::printf("%02x", b);
    std::printf("\n");
    char detail[256];
    std::snprintf(detail, sizeof(detail), "case %s output %zu", c.label, i);
    check_eq(static_cast<int>(o.kind) == e.kind, "kind", detail);
    check_eq(o.low_frequency_rumble == e.low, "low", detail);
    check_eq(o.high_frequency_rumble == e.high, "high", detail);
    check_eq(o.red == e.red, "red", detail);
    check_eq(o.green == e.green, "green", detail);
    check_eq(o.blue == e.blue, "blue", detail);
    check_eq(o.raw_report == hex(e.raw_hex), "raw_report", detail);
    for (std::size_t b = 0; b < 4; ++b) {
      check_eq(o.player_leds[b] == e.player_leds[b], "player_leds", detail);
      check_eq(o.flashing_player_leds[b] == e.flashing[b], "flashing", detail);
    }
  }
}

}  // namespace

int main() {
  for (const auto &c : build_cases()) {
    check_case(c);
  }
  if (failures == 0) {
    std::printf("p13a existing api compare ok\n");
    return 0;
  }
  std::printf("%d failure(s)\n", failures);
  return 1;
}

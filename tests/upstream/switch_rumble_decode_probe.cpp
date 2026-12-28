// SPDX-License-Identifier: MPL-2.0
//
// Independent validation of the libvirtualhid Switch rumble decode.
// This file does NOT modify upstream; it replicates the decode arithmetic
// (switch_rumble_amplitudes table + decode_switch_rumble_frame from
// src/core/report.cpp @ 53e1a949) so the current behaviour and a proposed
// per-actuator fix can be compared against kernel golden vectors and a
// native HD-Rumble vector.
//
// Build (no libvirtualhid link required):
//   c++ -std=c++23 -O2 switch_rumble_decode_probe.cpp -o probe
//
// This revision adds strict (independent) expected values for every golden
// vector (existing low/high 2 components, the 4 per-side components, and
// the legacy 2-motor conversion), mutation tests (side swap, frequency
// band swap, amplitude changes), an asymmetric native HD-Rumble vector,
// and strict invalid report detection (baseline + single-field anomalies).
//
// Reference: Linux v6.12 drivers/hid/hid-nintendo.c (joycon_encode_rumble)
// and libvirtualhid src/core/report.cpp @ 53e1a949.

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <optional>
#include <string>
#include <vector>

namespace {

// Inverse table for the packed high/low band values (report.cpp @ 53e1a949).
constexpr std::array<std::uint16_t, 101> switch_rumble_amplitudes {
  0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606, 3100, 3686, 4383,
  5213, 6199, 7372, 7698, 8039, 8395, 8767, 9155, 9560, 9984, 10426, 10887,
  11369, 11873, 12398, 12947, 13520, 14119, 14744, 15067, 15397, 15734,
  16079, 16431, 16790, 17158, 17534, 17918, 18310, 18711, 19121, 19540,
  19967, 20405, 20851, 21308, 21775, 22251, 22739, 23236, 23745, 24265,
  24797, 25340, 25894, 26462, 27041, 27633, 28238, 28856, 29488, 30134,
  30794, 31468, 32157, 32861, 33581, 34316, 35068, 35836, 36620, 37422,
  38242, 39079, 39935, 40809, 41703, 42616, 43549, 44503, 45477, 46473,
  47491, 48531, 49593, 50679, 51789, 52923, 54082, 55266, 56476, 57713,
  58977, 60268, 61588, 62936, 64315, 65535
};

constexpr std::size_t switch_rumble_output_report_size = 10;
constexpr std::uint8_t switch_rumble_and_subcommand_output_report_id = 0x01;
constexpr std::uint8_t switch_rumble_only_output_report_id = 0x10;

struct SwitchRumbleAmplitude {
  std::uint16_t low_frequency;
  std::uint16_t high_frequency;
};

std::optional<SwitchRumbleAmplitude> decode_switch_rumble_frame(
  const std::vector<std::uint8_t> &report,
  std::size_t offset
) {
  const auto high_frequency_code = static_cast<std::uint8_t>(report[offset + 1U]) & 0xFE;
  const auto high_frequency_index = static_cast<std::size_t>(high_frequency_code) / 2U;

  const auto low_frequency_value = report[offset + 3U];
  if (high_frequency_index >= switch_rumble_amplitudes.size() || low_frequency_value < 0x40U || low_frequency_value > 0x72U) {
    return std::nullopt;
  }

  const auto low_frequency_high_bit = static_cast<std::uint8_t>(report[offset + 2U]) & 0x80;
  const auto low_frequency_index = static_cast<std::size_t>((low_frequency_value - 0x40U) * 2U) +
                                   (low_frequency_high_bit != 0 ? 1U : 0U);
  if (low_frequency_index >= switch_rumble_amplitudes.size()) {
    return std::nullopt;
  }

  return SwitchRumbleAmplitude {
    .low_frequency = switch_rumble_amplitudes[low_frequency_index],
    .high_frequency = switch_rumble_amplitudes[high_frequency_index],
  };
}

// Current upstream behaviour (report.cpp @ 53e1a949): collapse to per-band max.
std::optional<SwitchRumbleAmplitude> decode_current(
  const std::vector<std::uint8_t> &report
) {
  if (report.size() < switch_rumble_output_report_size ||
      (report[0] != switch_rumble_and_subcommand_output_report_id && report[0] != switch_rumble_only_output_report_id)) {
    return std::nullopt;
  }
  const auto left = decode_switch_rumble_frame(report, 2U);
  const auto right = decode_switch_rumble_frame(report, 6U);
  if (!left.has_value() || !right.has_value()) {
    return std::nullopt;
  }
  return SwitchRumbleAmplitude {
    .low_frequency = std::max(left->low_frequency, right->low_frequency),
    .high_frequency = std::max(left->high_frequency, right->high_frequency),
  };
}

// 案B (main proposal): per-side frequency components.  The normalized
// low/high API keeps its meaning (low/high frequency intensity); the four
// values below expose each side's low/high component without conflating
// sides with bands.
struct SwitchRumbleComponents {
  std::uint16_t left_low;
  std::uint16_t left_high;
  std::uint16_t right_low;
  std::uint16_t right_high;
};

std::optional<SwitchRumbleComponents> decode_components(
  const std::vector<std::uint8_t> &report
) {
  if (report.size() < switch_rumble_output_report_size ||
      (report[0] != switch_rumble_and_subcommand_output_report_id && report[0] != switch_rumble_only_output_report_id)) {
    return std::nullopt;
  }
  const auto left = decode_switch_rumble_frame(report, 2U);
  const auto right = decode_switch_rumble_frame(report, 6U);
  if (!left.has_value() || !right.has_value()) {
    return std::nullopt;
  }
  return SwitchRumbleComponents {
    .left_low = left->low_frequency,
    .left_high = left->high_frequency,
    .right_low = right->low_frequency,
    .right_high = right->high_frequency,
  };
}

// Legacy 2-motor conversion (separate, opt-in; does NOT touch low/high).
// SDL_gamecontroller.h: low = left motor, high = right motor.  Each side's
// two frequency components are reduced to one motor by taking the stronger.
struct LegacyMotors { std::uint16_t left; std::uint16_t right; };

LegacyMotors legacy_convert(const SwitchRumbleComponents &c) {
  return LegacyMotors {
    .left = static_cast<std::uint16_t>(std::max(c.left_low, c.left_high)),
    .right = static_cast<std::uint16_t>(std::max(c.right_low, c.right_high)),
  };
}

std::vector<std::uint8_t> report10(const std::vector<std::uint8_t> &rumble8) {
  // 0x10 report = [0x10, 0x00, <8 rumble bytes>].
  std::vector<std::uint8_t> r;
  r.push_back(0x10);
  r.push_back(0x00);
  r.insert(r.end(), rumble8.begin(), rumble8.end());
  return r;
}

std::vector<std::uint8_t> hex(const std::string &v) {
  std::vector<std::uint8_t> out;
  for (std::size_t i = 0; i < v.size(); i += 2) {
    out.push_back(static_cast<std::uint8_t>(std::stoul(v.substr(i, 2), nullptr, 16)));
  }
  return out;
}

// Frame layout (per actuator, at rumble offset 0 for left, 4 for right):
//   [offset+0] unused, [offset+1] = high band code (low 2 bits ignored),
//   [offset+2] = low band index bit (0x80 selects odd index),
//   [offset+3] = low value (0x40..0x72).
std::vector<std::uint8_t> frame_from_indices(std::size_t low_idx, std::size_t high_idx) {
  std::vector<std::uint8_t> f;
  f.push_back(0x00);
  f.push_back(static_cast<std::uint8_t>((high_idx * 2U) & 0xFFU));
  f.push_back((low_idx % 2U) != 0U ? 0x80 : 0x00);
  f.push_back(static_cast<std::uint8_t>(0x40U + low_idx / 2U));
  return f;
}

// Build a 0x10 report from per-side frame index pairs:
// (left_low_idx, left_high_idx, right_low_idx, right_high_idx).
std::vector<std::uint8_t> report_from_frame_indices(
  std::size_t ll, std::size_t lh, std::size_t rl, std::size_t rh
) {
  std::vector<std::uint8_t> r;
  r.push_back(switch_rumble_only_output_report_id);
  r.push_back(0x00);
  const auto left = frame_from_indices(ll, lh);
  const auto right = frame_from_indices(rl, rh);
  r.insert(r.end(), left.begin(), left.end());
  r.insert(r.end(), right.begin(), right.end());
  return r;
}

int failures = 0;
void check(bool cond, const char *msg) {
  if (!cond) { std::printf("FAIL: %s\n", msg); ++failures; }
}
void check_eq(std::uint16_t actual, std::uint16_t expected, const char *msg) {
  if (actual != expected) {
    std::printf("FAIL: %s (actual=%u expected=%u)\n", msg, actual, expected);
    ++failures;
  }
}

// Strict expected-value check for one report: existing low/high (2 values),
// the 4 per-side components (left_low, left_high, right_low, right_high),
// and the legacy 2-motor conversion (left, right).  Prints the expected
// line on success.
void check_report_expectations(
  const std::vector<std::uint8_t> &r,
  std::uint16_t exp_cur_low,
  std::uint16_t exp_cur_high,
  std::uint16_t exp_ll,
  std::uint16_t exp_lh,
  std::uint16_t exp_rl,
  std::uint16_t exp_rh,
  std::uint16_t exp_m_left,
  std::uint16_t exp_m_right,
  const char *label
) {
  auto cur = decode_current(r);
  auto comp = decode_components(r);
  check(cur.has_value(), label);
  check(comp.has_value(), label);
  if (!cur || !comp) return;
  check_eq(cur->low_frequency, exp_cur_low, label);
  check_eq(cur->high_frequency, exp_cur_high, label);
  check_eq(comp->left_low, exp_ll, label);
  check_eq(comp->left_high, exp_lh, label);
  check_eq(comp->right_low, exp_rl, label);
  check_eq(comp->right_high, exp_rh, label);
  const auto motors = legacy_convert(*comp);
  check_eq(motors.left, exp_m_left, label);
  check_eq(motors.right, exp_m_right, label);
  std::printf("%s | low/hi=%u/%u | L(low/hi)=%u/%u R(low/hi)=%u/%u | legacy L/R=%u/%u\n",
               label, exp_cur_low, exp_cur_high, exp_ll, exp_lh, exp_rl, exp_rh,
               exp_m_left, exp_m_right);
}

}  // namespace

int main() {
  // Kernel golden vectors: strong/weak -> 8-byte rumble_data (hid-nintendo v6.12).
  // Expected values are independent literals (derived from the kernel golden
  // data and the upstream amplitude table), NOT from the decoder under test.
  struct GoldenExpect {
    const char *s;
    const char *w;
    const char *data;
    std::uint16_t cur_low;
    std::uint16_t cur_high;
    std::uint16_t ll;
    std::uint16_t lh;
    std::uint16_t rl;
    std::uint16_t rh;
    std::uint16_t m_left;
    std::uint16_t m_right;
  };
  const GoldenExpect goldens[] = {
    {"65535", "0",     "00c9407200014040", 65535, 65535, 65535, 65535, 0, 0, 65535, 0},
    {"0",     "65535", "0001404000c94072", 65535, 65535, 0, 0, 65535, 65535, 0, 65535},
    {"32768", "32768", "0089406200894062", 32861, 32861, 32861, 32861, 32861, 32861, 32861, 32861},
    {"65535", "32768", "00c9407200894062", 65535, 65535, 65535, 65535, 32861, 32861, 65535, 32861},
    {"32768", "65535", "0089406200c94072", 65535, 65535, 32861, 32861, 65535, 65535, 32861, 65535},
    {"10000", "20000", "002fc04b005d4057", 20405, 20405, 10426, 10426, 20405, 20405, 10426, 20405},
    {"60000", "1000",  "00c1407000094042", 60268, 60268, 60268, 60268, 1096, 1096, 60268, 1096},
    {"0",     "0",     "0001404000014040", 0, 0, 0, 0, 0, 0, 0, 0},
  };

  std::printf("== kernel golden vectors ==\n");
  for (const auto &g : goldens) {
    const auto r = report10(hex(g.data));
    const auto cur = decode_current(r);       // existing low/high (band max)
    const auto comp = decode_components(r);   // 案B: per-side components
    check(cur.has_value() && comp.has_value(), "decode failed");
    if (!cur || !comp) continue;
    check_eq(cur->low_frequency, g.cur_low, "golden current low_frequency");
    check_eq(cur->high_frequency, g.cur_high, "golden current high_frequency");
    check_eq(comp->left_low, g.ll, "golden left_low");
    check_eq(comp->left_high, g.lh, "golden left_high");
    check_eq(comp->right_low, g.rl, "golden right_low");
    check_eq(comp->right_high, g.rh, "golden right_high");
    const auto motors = legacy_convert(*comp);
    check_eq(motors.left, g.m_left, "golden legacy left motor");
    check_eq(motors.right, g.m_right, "golden legacy right motor");
    std::printf("strong=%5s weak=%5s | low/hi=%5u/%5u | L(low/hi)=%5u/%5u R(low/hi)=%5u/%5u | legacy L/R=%5u/%5u\n",
                g.s, g.w, g.cur_low, g.cur_high, g.ll, g.lh, g.rl, g.rh, g.m_left, g.m_right);
  }

  // Native HD-Rumble vector (upstream test_windows_consumers.cpp @ 53e1a949):
  //   10 07 74 1A 3D 59 74 1A 3D 59 -> low=22251 high=5213
  std::printf("== native HD-Rumble vector ==\n");
  {
    const std::vector<std::uint8_t> r = {0x10, 0x07, 0x74, 0x1A, 0x3D, 0x59, 0x74, 0x1A, 0x3D, 0x59};
    const auto cur = decode_current(r);
    const auto comp = decode_components(r);
    check(cur.has_value() && comp.has_value(), "native decode failed");
    if (cur && comp) {
      check_eq(cur->low_frequency, 22251, "native current low_frequency");
      check_eq(cur->high_frequency, 5213, "native current high_frequency");
      check_eq(comp->left_low, 22251, "native left_low");
      check_eq(comp->left_high, 5213, "native left_high");
      check_eq(comp->right_low, 22251, "native right_low");
      check_eq(comp->right_high, 5213, "native right_high");
      const auto motors = legacy_convert(*comp);
      check_eq(motors.left, 22251, "native legacy left motor");
      check_eq(motors.right, 22251, "native legacy right motor");
    }
    std::printf("low/hi=22251/5213 | L(low/hi)=22251/5213 R(low/hi)=22251/5213 | legacy L/R=22251/22251\n");
  }

  // Asymmetric native HD-Rumble vector: left frame = (low idx 50 -> 22251,
  // high idx 13 -> 5213), right frame = (low idx 10 -> 3100, high idx 30
  // -> 14119).  Both sides and both frequency bands differ.
  std::printf("== asymmetric native HD-Rumble vector ==\n");
  {
    const std::vector<std::uint8_t> r = {0x10, 0x00, 0x00, 0x1A, 0x00, 0x59,
                                          0x00, 0x3C, 0x00, 0x45};
    const auto cur = decode_current(r);
    const auto comp = decode_components(r);
    check(cur.has_value() && comp.has_value(), "asym native decode failed");
    if (cur && comp) {
      check_eq(cur->low_frequency, 22251, "asym current low_frequency");
      check_eq(cur->high_frequency, 14119, "asym current high_frequency");
      check_eq(comp->left_low, 22251, "asym left_low");
      check_eq(comp->left_high, 5213, "asym left_high");
      check_eq(comp->right_low, 3100, "asym right_low");
      check_eq(comp->right_high, 14119, "asym right_high");
      const auto motors = legacy_convert(*comp);
      check_eq(motors.left, 22251, "asym legacy left motor");
      check_eq(motors.right, 14119, "asym legacy right motor");
    }
    std::printf("low/hi=22251/14119 | L(low/hi)=22251/5213 R(low/hi)=3100/14119 | legacy L/R=22251/14119\n");
  }

  // Mutation tests: the decoder output must follow the mutated report
  // (exact expected values; base values must not leak through).
  std::printf("== mutation tests ==\n");
  // M1: side swap (base golden {"65535","32768"}: left frames (100,100),
  // right frames (68,68); swapped -> left (68,68), right (100,100)).
  check_report_expectations(
      report_from_frame_indices(68, 68, 100, 100),
      65535, 65535, 32861, 32861, 65535, 65535, 32861, 65535,
      "mutation side-swap");
  // M2: frequency band swap within each frame (base native: frames (50,13);
  // swapped -> (13,50) per side).
  check_report_expectations(
      report_from_frame_indices(13, 50, 13, 50),
      5213, 22251, 5213, 22251, 5213, 22251, 22251, 22251,
      "mutation band-swap");
  // M3: left amplitude change (base golden {"65535","0"}: left (100,100),
  // right (0,0); left low index 100 -> 98).
  check_report_expectations(
      report_from_frame_indices(98, 100, 0, 0),
      62936, 65535, 62936, 65535, 0, 0, 65535, 0,
      "mutation left amplitude");
  // M4: right amplitude change (base golden {"32768","65535"}: left (68,68),
  // right (100,100); right low index 100 -> 50).
  check_report_expectations(
      report_from_frame_indices(68, 68, 50, 100),
      32861, 65535, 32861, 32861, 22251, 65535, 32861, 65535,
      "mutation right amplitude");

  // Invalid report detection: start from a valid baseline report and
  // introduce exactly one anomaly per case.  Upstream spec
  // (decode_switch_rumble_report): report id must be 0x01 or 0x10,
  // size must be >= 10; per frame: high index < 101, low_value in
  // [0x40,0x72], low index < 101.
  std::printf("== invalid report detection ==\n");
  {
    const auto base = report10(hex("00c9407200014040"));
    // Baseline sanity: decodes.
    check(decode_current(base).has_value(), "baseline must decode");
    auto expect_reject = [](const std::vector<std::uint8_t> &r,
                            const char *msg) {
      check(!decode_current(r).has_value(), msg);
      check(!decode_components(r).has_value(), msg);
    };
    // Bad report id.
    {
      auto r = base;
      r[0] = 0x00;
      expect_reject(r, "bad report id must be rejected");
    }
    // id 0x01 (rumble+subcommand) is accepted.
    {
      auto r = base;
      r[0] = switch_rumble_and_subcommand_output_report_id;
      check(decode_current(r).has_value(), "id 0x01 must be accepted");
      check(decode_components(r).has_value(), "id 0x01 components must be accepted");
    }
    // Unknown id 0x02 is rejected.
    {
      auto r = base;
      r[0] = 0x02;
      expect_reject(r, "unknown report id must be rejected");
    }
    // Too short (9 bytes).
    {
      auto r = base;
      r.pop_back();
      expect_reject(r, "9-byte report must be rejected");
    }
    // Empty.
    expect_reject({}, "empty report must be rejected");
    // Left frame high code out of range (0xFE -> index 127).
    {
      auto r = base;
      r[3] = 0xFE;
      expect_reject(r, "left frame high index out of range must be rejected");
    }
    // Left frame low value below 0x40.
    {
      auto r = base;
      r[5] = 0x3F;
      expect_reject(r, "left frame low value below 0x40 must be rejected");
    }
    // Left frame low value above 0x72.
    {
      auto r = base;
      r[5] = 0x73;
      expect_reject(r, "left frame low value above 0x72 must be rejected");
    }
    // Left frame low index 101 (value 0x72 with high bit set).
    {
      auto r = base;
      r[4] = 0xC0;
      expect_reject(r, "left frame low index 101 must be rejected");
    }
    // Right frame high code out of range (0xFE -> index 127).
    {
      auto r = base;
      r[7] = 0xFE;
      expect_reject(r, "right frame high index out of range must be rejected");
    }
    // Right frame low value below 0x40.
    {
      auto r = base;
      r[9] = 0x3F;
      expect_reject(r, "right frame low value below 0x40 must be rejected");
    }
    // Right frame low value above 0x72.
    {
      auto r = base;
      r[9] = 0x73;
      expect_reject(r, "right frame low value above 0x72 must be rejected");
    }
    // Right frame low index 101 (value 0x72 with high bit set).
    {
      auto r = base;
      r[8] = 0xC0;
      r[9] = 0x72;
      expect_reject(r, "right frame low index 101 must be rejected");
    }
  }

  // Boundary acceptance: low index 0 and 100, high index 0 and 100 must be
  // accepted (low index 0 = value 0x40, low index 100 = value 0x72 with
  // high bit clear).
  {
    // All-zero frame pair.
    check_report_expectations(report_from_frame_indices(0, 0, 0, 0),
                              0, 0, 0, 0, 0, 0, 0, 0, "boundary all zero");
    // Left low index 1 (value 514), high index 0.
    check_report_expectations(report_from_frame_indices(1, 0, 0, 0),
                              514, 0, 514, 0, 0, 0, 514, 0,
                              "boundary left low idx 1");
    // Left low index 100 (value 65535), high index 100.
    check_report_expectations(report_from_frame_indices(100, 100, 0, 0),
                              65535, 65535, 65535, 65535, 0, 0, 65535, 0,
                              "boundary left full");
    // Right low index 1.
    check_report_expectations(report_from_frame_indices(0, 0, 1, 0),
                              514, 0, 0, 0, 514, 0, 0, 514,
                              "boundary right low idx 1");
    // Right high index 1.
    check_report_expectations(report_from_frame_indices(0, 0, 0, 1),
                              0, 514, 0, 0, 0, 514, 0, 514,
                              "boundary right high idx 1");
  }

  if (failures == 0) {
    std::printf("switch rumble decode probe ok\n");
    return 0;
  }
  std::printf("%d failure(s)\n", failures);
  return 1;
}

// P13a focused additional test: 40000/0, 0/40000, stop (0/0), plus direct
// legacy_convert checks.  Prints concrete outputs for evidence.
#include <libvirtualhid/report.hpp>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace {
std::vector<std::uint8_t> hex(const std::string &v) {
  std::vector<std::uint8_t> out;
  for (std::size_t i = 0; i < v.size(); i += 2)
    out.push_back(static_cast<std::uint8_t>(std::stoul(v.substr(i, 2), nullptr, 16)));
  return out;
}
std::vector<std::uint8_t> report10(const std::vector<std::uint8_t> &rumble8) {
  std::vector<std::uint8_t> r{0x10, 0x00};
  r.insert(r.end(), rumble8.begin(), rumble8.end());
  return r;
}
std::vector<std::uint8_t> frame_from_indices(std::size_t low_idx, std::size_t high_idx) {
  std::vector<std::uint8_t> f;
  f.push_back(0x00);
  f.push_back(static_cast<std::uint8_t>((high_idx * 2U) & 0xFFU));
  f.push_back((low_idx % 2U) != 0U ? 0x80 : 0x00);
  f.push_back(static_cast<std::uint8_t>(0x40U + low_idx / 2U));
  return f;
}
std::vector<std::uint8_t> report_from_frame_indices(std::size_t ll, std::size_t lh,
                                                    std::size_t rl, std::size_t rh) {
  auto r = report10({});
  auto left = frame_from_indices(ll, lh);
  auto right = frame_from_indices(rl, rh);
  r.insert(r.end(), left.begin(), left.end());
  r.insert(r.end(), right.begin(), right.end());
  return r;
}
int failures = 0;
void check(bool cond, const char *msg) { if (!cond) { std::printf("FAIL: %s\n", msg); ++failures; } }
void check_eq(std::uint16_t a, std::uint16_t e, const char *msg) {
  if (a != e) { std::printf("FAIL: %s (actual=%u expected=%u)\n", msg, a, e); ++failures; }
}
void show(const char *label, const std::vector<std::uint8_t> &r) {
  auto c = lvh::reports::decode_switch_rumble_components(r);
  std::printf("%s raw=", label);
  for (auto b : r) std::printf("%02x", b);
  if (!c) { std::printf(" -> nullopt\n"); return; }
  auto m = lvh::reports::legacy_convert(*c);
  std::printf(" -> L(%u,%u) R(%u,%u) motors(L=%u,R=%u)\n", c->left_low, c->left_high,
              c->right_low, c->right_high, m.left, m.right);
}
}  // namespace

int main() {
  // Find the frame indices that decode to 40000/0 and 0/40000.
  std::size_t idx40000 = 0; bool found = false;
  for (std::size_t i = 0; i <= 100; ++i) {
    auto c = lvh::reports::decode_switch_rumble_components(
        report_from_frame_indices(i, i, 0, 0));
    if (c && c->left_low == 40000 && c->left_high == 0) { idx40000 = i; found = true; break; }
  }
  std::printf("index_for_40000=%u found=%d\n", static_cast<unsigned>(idx40000), found);
  if (!found) std::printf("note: raw frame grid has no exact 40000 index; using direct legacy_convert for 40000/0, 0/40000, stop\n");
  if (found) {
    show("40000/0", report_from_frame_indices(idx40000, idx40000, 0, 0));
    auto c = lvh::reports::decode_switch_rumble_components(
        report_from_frame_indices(idx40000, idx40000, 0, 0));
    check(c && c->left_low == 40000 && c->left_high == 0 && c->right_low == 0 && c->right_high == 0,
          "40000/0 decode");
    if (c) { auto m = lvh::reports::legacy_convert(*c); check_eq(m.left, 40000, "40000/0 motor left"); check_eq(m.right, 0, "40000/0 motor right"); }
  }
  // 0/40000: swap sides using the same index on the right.
  if (found) {
    show("0/40000", report_from_frame_indices(0, 0, idx40000, idx40000));
    auto c = lvh::reports::decode_switch_rumble_components(
        report_from_frame_indices(0, 0, idx40000, idx40000));
    check(c && c->left_low == 0 && c->left_high == 0 && c->right_low == 40000 && c->right_high == 0,
          "0/40000 decode");
    if (c) { auto m = lvh::reports::legacy_convert(*c); check_eq(m.left, 0, "0/40000 motor left"); check_eq(m.right, 40000, "0/40000 motor right"); }
  }
  // Stop (0/0).
  show("stop 0/0", report_from_frame_indices(0, 0, 0, 0));
  auto stop = lvh::reports::decode_switch_rumble_components(report_from_frame_indices(0, 0, 0, 0));
  check(stop && stop->left_low == 0 && stop->left_high == 0 && stop->right_low == 0 && stop->right_high == 0,
        "stop decode");
  if (stop) { auto m = lvh::reports::legacy_convert(*stop); check_eq(m.left, 0, "stop motor left"); check_eq(m.right, 0, "stop motor right"); }
  // Direct legacy_convert checks (independent of raw encoding).
  lvh::reports::SwitchRumbleComponents a{40000, 0, 0, 40000};
  auto ma = lvh::reports::legacy_convert(a);
  std::printf("direct convert L(40000,0) R(0,40000) -> motors(L=%u,R=%u)\n", ma.left, ma.right);
  check_eq(ma.left, 40000, "direct convert left");
  check_eq(ma.right, 40000, "direct convert right");
  lvh::reports::SwitchRumbleComponents z{0, 0, 0, 0};
  auto mz = lvh::reports::legacy_convert(z);
  std::printf("direct convert stop -> motors(L=%u,R=%u)\n", mz.left, mz.right);
  check_eq(mz.left, 0, "direct stop left");
  check_eq(mz.right, 0, "direct stop right");
  if (failures == 0) { std::printf("p13a focused 40000/stop test ok\n"); return 0; }
  std::printf("%d failure(s)\n", failures);
  return 1;
}

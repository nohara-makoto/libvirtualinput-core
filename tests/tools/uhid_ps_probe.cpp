// P14a exploratory reference probe (real kernel only, no preload):
// creates a PlayStation gamepad through libvirtualhid's real UHID backend,
// records kernel-generated evdev nodes/capabilities, streams evdev events
// while submitting scripted GamepadState values, and issues FF_RUMBLE
// ioctls on the main node while printing libvirtualhid output callbacks.
#include <libvirtualhid/libvirtualhid.hpp>

#include <linux/input.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>

#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

namespace {

std::int64_t mono_ms() {
  using namespace std::chrono;
  return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

std::string read_file(const std::filesystem::path &path) {
  std::ifstream in(path);
  std::string s;
  std::getline(in, s);
  return s;
}

struct NodeInfo {
  std::string hid_path;
  std::string name;
  std::string event_node;
  std::string ff_caps;
  std::string keys_caps;
  std::string abs_caps;
};

std::vector<NodeInfo> discover(unsigned vid, unsigned pid) {
  if (const char *devlist = std::getenv("P14_DEVLIST_JSON")) {
    // Preload path: read vinputctl list JSON (virtual devices have no sysfs).
    std::ifstream in(devlist);
    std::string content((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::vector<NodeInfo> out;
    std::size_t pos = 0;
    while (true) {
      const auto npos = content.find("\"name\"", pos);
      if (npos == std::string::npos) break;
      const auto colon = content.find(':', npos);
      const auto q1 = content.find('"', colon);
      const auto q2 = content.find('"', q1 + 1);
      const auto epos = content.find("\"event_node\"", q2);
      if (q1 == std::string::npos || q2 == std::string::npos || epos == std::string::npos) break;
      const auto eq1 = content.find('"', content.find(':', epos));
      const auto eq2 = content.find('"', eq1 + 1);
      NodeInfo info;
      info.hid_path = "preload";
      info.name = content.substr(q1 + 1, q2 - q1 - 1);
      info.event_node = content.substr(eq1 + 1, eq2 - eq1 - 1);
      out.push_back(info);
      pos = eq2;
    }
    std::sort(out.begin(), out.end(), [](const NodeInfo &a, const NodeInfo &b) { return a.event_node < b.event_node; });
    return out;
  }
  // Discover via /sys/class/input/event* (device symlink -> inputN), which
  // hid-playstation populates for the gamepad/motion/touchpad children.
  std::vector<NodeInfo> out;
  std::error_code ec;
  char idbuf[32];
  std::snprintf(idbuf, sizeof(idbuf), "%04X:%04X", vid, pid);
  std::string hid_path;
  const char *uniq_env = std::getenv("P14_UNIQ");
  const std::string want_uniq = uniq_env ? uniq_env : "02:00:00:00:00:07";
  for (const auto &entry : std::filesystem::directory_iterator("/sys/bus/hid/devices", ec)) {
    if (entry.path().filename().string().find(idbuf) == std::string::npos) continue;
    // Identify the device by its UHID uniq (this probe's stable_id), never
    // by VID/PID alone, so physical controllers are never touched.
    std::string uniq;
    {
      std::ifstream uevent(entry.path() / "uevent");
      std::string line;
      while (std::getline(uevent, line)) {
        if (line.rfind("HID_UNIQ=", 0) == 0) { uniq = line.substr(9); break; }
      }
    }
    for (auto &ch : uniq) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    std::string want = want_uniq;
    for (auto &ch : want) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (uniq != want) continue;
    hid_path = entry.path().string();
    break;
  }
  if (hid_path.empty()) return out;
  for (const auto &ev : std::filesystem::directory_iterator("/sys/class/input", ec)) {
    const auto ename = ev.path().filename().string();
    if (ename.rfind("event", 0) != 0) continue;
    std::error_code ec2;
    const auto canon_input = std::filesystem::canonical(ev.path() / "device", ec2);
    std::error_code ec4;
    const auto canon_hid = std::filesystem::canonical(hid_path, ec4);
    if (ec2 || ec4 || canon_input.string().find(canon_hid.string()) == std::string::npos) continue;
    const auto &input_dir = canon_input;
    NodeInfo info;
    info.hid_path = hid_path;
    info.name = read_file(input_dir / "name");
    info.ff_caps = read_file(input_dir / "capabilities" / "ff");
    info.keys_caps = read_file(input_dir / "capabilities" / "key");
    info.abs_caps = read_file(input_dir / "capabilities" / "absolute");
    info.event_node = "/dev/input/" + ename;
    out.push_back(info);
  }
  std::sort(out.begin(), out.end(), [](const NodeInfo &a, const NodeInfo &b) { return a.event_node < b.event_node; });
  return out;
}

void reader_loop(const std::string &node, std::atomic<bool> &running) {
  int fd = -1;
  for (int i = 0; i < 100 && fd < 0; ++i) {
    fd = ::open(node.c_str(), O_RDONLY | O_NONBLOCK);
    if (fd < 0) std::this_thread::sleep_for(std::chrono::milliseconds(20));
  }
  std::printf("READER %s fd=%d errno=%d\n", node.c_str(), fd, errno);
  std::fflush(stdout);
  if (fd < 0) return;
  std::vector<input_event> events;
  events.resize(64);
  while (running.load()) {
    auto n = ::read(fd, events.data(), events.size() * sizeof(input_event));
    if (n > 0) {
      const auto count = static_cast<std::size_t>(n) / sizeof(input_event);
      const auto t = mono_ms();
      for (std::size_t i = 0; i < count; ++i) {
        const auto &ev = events[i];
        if (ev.type == EV_SYN && ev.code == SYN_REPORT) continue;
        std::printf("EV %s %lld type=%u code=%u value=%d\n", node.c_str(),
                    static_cast<long long>(t), ev.type, ev.code, ev.value);
      }
      std::fflush(stdout);
    } else {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
  }
  ::close(fd);
}

void mark(const char *label) {
  std::printf("MARK %s %lld\n", label, static_cast<long long>(mono_ms()));
  std::fflush(stdout);
}

}  // namespace

int main(int argc, char **argv) {
  const std::string kind = argc > 1 ? argv[1] : "ds5bt";
  auto runtime = lvh::Runtime::create({lvh::BackendKind::platform_default});
  if (!runtime) { std::printf("no runtime\n"); return 1; }

  lvh::DeviceProfile profile;
  if (kind == "ds5usb") profile = lvh::profiles::dualsense_usb();
  else if (kind == "ds4bt") profile = lvh::profiles::dualshock4();
  else if (kind == "ds4usb") profile = lvh::profiles::dualshock4_usb();
  else profile = lvh::profiles::dualsense();

  std::printf("PROFILE %s vid=0x%04x pid=0x%04x bus=%d report_id=%d in=%zu out=%zu rd=%zu\n",
              kind.c_str(), profile.vendor_id, profile.product_id, static_cast<int>(profile.bus_type),
              profile.report_id, profile.input_report_size, profile.output_report_size,
              profile.report_descriptor.size());
  std::fflush(stdout);

  lvh::CreateGamepadOptions options;
  options.profile = profile;
  lvh::GamepadMetadata md;
  md.global_index = 0;
  md.client_relative_index = 3;
  md.client_type = lvh::ClientControllerType::playstation;
  md.has_motion_sensors = true;
  md.has_touchpad = true;
  md.has_rgb_led = true;
  md.stable_id = "02:00:00:00:00:07";
  options.metadata = md;

  auto created = lvh::GamepadStateAdapter::create(*runtime, options);
  if (!created) {
    std::printf("create failed: %s\n", created.status.message().c_str());
    return 2;
  }
  auto adapter = std::move(created.adapter);
  adapter->set_output_callback([](const lvh::GamepadOutput &output) {
    std::printf("OUT kind=%d low=%u high=%u lefttrig=%u righttrig=%u red=%u green=%u blue=%u hex=",
                static_cast<int>(output.kind), output.low_frequency_rumble,
                output.high_frequency_rumble, output.left_trigger_rumble,
                output.right_trigger_rumble, output.red, output.green, output.blue);
    for (const auto byte : output.raw_report) std::printf("%02x", byte);
    std::printf("\n");
    std::fflush(stdout);
  });

  // Discover kernel-created nodes (retry briefly).
  std::vector<NodeInfo> nodes;
  for (int i = 0; i < 40 && nodes.empty(); ++i) {
    nodes = discover(profile.vendor_id, profile.product_id);
    if (nodes.empty()) std::this_thread::sleep_for(std::chrono::milliseconds(50));
  }
  for (const auto &n : nodes) {
    std::printf("NODE hid=%s name=%s event=%s ff=%s key=%s abs=%s\n", n.hid_path.c_str(),
                n.name.c_str(), n.event_node.c_str(), n.ff_caps.c_str(),
                n.keys_caps.c_str(), n.abs_caps.c_str());
  }
  std::fflush(stdout);

  // Capability dump via evdev ioctls (authoritative interface).
  for (const auto &n : nodes) {
    int fd = -1;
    for (int i = 0; i < 100 && fd < 0; ++i) {
      fd = ::open(n.event_node.c_str(), O_RDONLY);
      if (fd < 0) std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    if (fd < 0) {
      std::printf("CAP node=%s open-failed errno=%d\n", n.event_node.c_str(), errno);
      continue;
    }
    input_id id{};
    if (::ioctl(fd, EVIOCGID, &id) == 0) {
      std::printf("CAP node=%s id bustype=0x%04x vendor=0x%04x product=0x%04x version=0x%04x\n",
                  n.event_node.c_str(), id.bustype, id.vendor, id.product, id.version);
    }
    char namebuf[256] = {};
    if (::ioctl(fd, EVIOCGNAME(sizeof(namebuf)), namebuf) > 0) {
      std::printf("CAP node=%s name=%s\n", n.event_node.c_str(), namebuf);
    }
    char uniqbuf[256] = {};
    if (::ioctl(fd, EVIOCGUNIQ(sizeof(uniqbuf)), uniqbuf) > 0) {
      std::printf("CAP node=%s uniq=%s\n", n.event_node.c_str(), uniqbuf);
    }
    char physbuf[256] = {};
    if (::ioctl(fd, EVIOCGPHYS(sizeof(physbuf)), physbuf) > 0) {
      std::printf("CAP node=%s phys=%s\n", n.event_node.c_str(), physbuf);
    }
    const unsigned types[] = {EV_KEY, EV_REL, EV_ABS, EV_MSC, EV_SW, EV_LED, EV_SND, 0x15 /* EV_FF */};
    for (const unsigned type : types) {
      unsigned char bits[128] = {};
      const long rc = ::ioctl(fd, EVIOCGBIT(type, sizeof(bits)), bits);
      if (rc <= 0) continue;
      std::printf("CAP node=%s bits type=%u codes=", n.event_node.c_str(), type);
      bool first = true;
      const int nbytes = static_cast<int>(rc); // EVIOCGBIT already returns byte count
      for (int code = 0; code < nbytes * 8; ++code) {
        if (bits[code / 8] & (1 << (code % 8))) {
          std::printf("%s%d", first ? "" : ",", code);
          first = false;
        }
      }
      std::printf("\n");
    }
    unsigned char propbits[16] = {};
    if (::ioctl(fd, EVIOCGPROP(sizeof(propbits)), propbits) > 0) {
      std::printf("CAP node=%s props=", n.event_node.c_str());
      bool first = true;
      for (int code = 0; code < 128; ++code) {
        if (propbits[code / 8] & (1 << (code % 8))) {
          std::printf("%s%d", first ? "" : ",", code);
          first = false;
        }
      }
      std::printf("\n");
    }
    for (int code = 0; code < 0x40; ++code) {
      input_absinfo ai{};
      if (::ioctl(fd, EVIOCGABS(code), &ai) == 0) {
        std::printf("CAP node=%s abs code=%d min=%d max=%d fuzz=%d flat=%d resolution=%d value=%d\n",
                    n.event_node.c_str(), code, ai.minimum, ai.maximum, ai.fuzz, ai.flat, ai.resolution, ai.value);
      }
    }
    {
      int slotvals[3] = {ABS_MT_TRACKING_ID, -99, -99};
      const long rc = ::ioctl(fd, EVIOCGMTSLOTS(sizeof(slotvals)), slotvals);
      std::printf("CAP node=%s mtslots rc=%ld tracking=%d,%d errno=%d\n", n.event_node.c_str(), rc,
                  slotvals[1], slotvals[2], errno);
    }
    ::close(fd);
    std::fflush(stdout);
  }

  if (nodes.empty()) { std::printf("no nodes discovered\n"); return 3; }

  std::atomic<bool> running {true};
  std::vector<std::thread> readers;
  for (const auto &n : nodes) {
    readers.emplace_back(reader_loop, n.event_node, std::ref(running));
  }
  std::this_thread::sleep_for(std::chrono::milliseconds(300));
  if (const char *gofile = std::getenv("P14_GO_FILE")) {
    for (int i = 0; i < 500; ++i) {
      if (std::filesystem::exists(gofile)) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
  }

  using enum lvh::GamepadButton;
  lvh::GamepadState state;
  state.buttons.set(a);
  state.buttons.set(left_shoulder);
  if (std::getenv("P14_DPAD_UP")) state.buttons.set(dpad_up);
  state.left_stick = {.x = 0.5F, .y = -0.25F};
  state.right_stick = {.x = -1.0F, .y = 1.0F};
  state.left_trigger = 0.75F;
  mark("state1-buttons-sticks-trigger");
  auto st = adapter->set_state(state);
  if (const char *go2 = std::getenv("P14_GO2_FILE")) {
    // Hold state1 until the checker has taken its unread snapshot.
    for (int i = 0; i < 600; ++i) {
      if (std::filesystem::exists(go2)) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
  }
  std::printf("SET_STATE1 ok=%d %s\n", st.ok() ? 1 : 0, st.message().c_str());
  std::fflush(stdout);
  std::this_thread::sleep_for(std::chrono::milliseconds(std::getenv("P14_STATE_HOLD_MS") ? std::atol(std::getenv("P14_STATE_HOLD_MS")) : 600));

  state = {};
  state.gyroscope = lvh::Vector3 {.x = 0.5F, .y = -0.25F, .z = 1.0F};
  state.acceleration = lvh::Vector3 {.x = 1.0F, .y = 9.80665F, .z = -2.0F};
  state.touchpad_contacts[0] = {.id = 5, .active = true, .x = 0.25F, .y = 0.75F};
  mark("state2-motion-touch");
  st = adapter->set_state(state);
  std::printf("SET_STATE2 ok=%d %s\n", st.ok() ? 1 : 0, st.message().c_str());
  std::fflush(stdout);
  std::this_thread::sleep_for(std::chrono::milliseconds(600));

  if (std::getenv("P14_TOUCH_SEQ")) {
    // Extended touch phases for the P15a differential: 1 finger, 2 fingers,
    // partial release (finger 2 up, finger 1 moved), full release.
    state = {};
    state.touchpad_contacts[0] = {.id = 5, .active = true, .x = 0.25F, .y = 0.75F};
    mark("touch1");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(2500));
    state.touchpad_contacts[1] = {.id = 9, .active = true, .x = 0.6F, .y = 0.3F};
    mark("touch2");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(2500));
    state.touchpad_contacts[1] = {};
    state.touchpad_contacts[0].x = 0.3F;
    state.touchpad_contacts[0].y = 0.7F;
    mark("touch_partial");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(2500));
    state = {};
    mark("touch_released");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(1500));
  }
  if (std::getenv("P14_FLOOD")) {
    // Flood alternating stick values with no pacing so unconsumed reader
    // queues overflow and report SYN_DROPPED (kernel evdev semantics).
    for (int i = 0; i < 4000; ++i) {
      state = {};
      state.left_stick = {.x = (i % 2 == 0) ? 0.5F : -0.5F, .y = 0.0F};
      (void)adapter->set_state(state);
    }
    state = {};
    state.left_stick = {.x = 0.5F, .y = -0.25F};
    mark("flood-done");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(3000));
  }

  if (argc > 2 && std::string(argv[2]) == "buttons") {
    // Per-button press/release sweep for differential key-code capture.
    const std::pair<const char *, lvh::GamepadButton> buttons[] = {
        {"south", lvh::GamepadButton::a}, {"east", lvh::GamepadButton::b},
        {"west", lvh::GamepadButton::x}, {"north", lvh::GamepadButton::y},
        {"tl", lvh::GamepadButton::left_shoulder}, {"tr", lvh::GamepadButton::right_shoulder},
        {"select", lvh::GamepadButton::back}, {"start", lvh::GamepadButton::start},
        {"mode", lvh::GamepadButton::guide}, {"thumbl", lvh::GamepadButton::left_stick},
        {"thumbr", lvh::GamepadButton::right_stick}, {"touchpadbtn", lvh::GamepadButton::touchpad},
        {"misc1", lvh::GamepadButton::misc1},
    };
    for (const auto &[label, btn] : buttons) {
      state = {};
      state.buttons.set(btn);
      mark(label);
      (void)adapter->set_state(state);
      std::this_thread::sleep_for(std::chrono::milliseconds(250));
      state = {};
      (void)adapter->set_state(state);
      std::this_thread::sleep_for(std::chrono::milliseconds(150));
    }
    state = {};
    state.left_trigger = 1.0F;
    mark("tl2-digital");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    state = {};
    state.right_trigger = 1.0F;
    mark("tr2-digital");
    (void)adapter->set_state(state);
    std::this_thread::sleep_for(std::chrono::milliseconds(250));
  }

  state = {};
  mark("state3-neutral");
  st = adapter->set_state(state);
  std::printf("SET_STATE3 ok=%d %s\n", st.ok() ? 1 : 0, st.message().c_str());
  std::fflush(stdout);
  std::this_thread::sleep_for(std::chrono::milliseconds(400));

  // FF on the first node that advertises FF bits.
  std::string ff_node;
  for (const auto &n : nodes) {
    if (!n.ff_caps.empty() && n.ff_caps != "0") { ff_node = n.event_node; break; }
  }
  if (!ff_node.empty()) {
    int fd = ::open(ff_node.c_str(), O_RDWR);
    if (fd >= 0) {
      ff_effect fx{};
      fx.type = FF_RUMBLE;
      fx.id = -1;
      fx.u.rumble.strong_magnitude = 40000;
      fx.u.rumble.weak_magnitude = 30000;
      fx.replay.length = 2000;
      if (::ioctl(fd, EVIOCSFF, &fx) == 0) {
        mark("ff-upload-play");
        input_event ev{};
        ev.type = EV_FF; ev.code = static_cast<std::uint16_t>(fx.id); ev.value = 1;
        (void)::write(fd, &ev, sizeof(ev));
        std::this_thread::sleep_for(std::chrono::milliseconds(600));
        mark("ff-gain-half");
        ev.code = FF_GAIN; ev.value = 32768;
        (void)::write(fd, &ev, sizeof(ev));
        std::this_thread::sleep_for(std::chrono::milliseconds(400));
        mark("ff-stop");
        ev.type = EV_FF; ev.code = static_cast<std::uint16_t>(fx.id); ev.value = 0;
        (void)::write(fd, &ev, sizeof(ev));
        std::this_thread::sleep_for(std::chrono::milliseconds(400));
        (void)::ioctl(fd, EVIOCRMFF, fx.id);
      } else {
        std::printf("EVIOCSFF failed errno=%d\n", errno);
      }
      ::close(fd);
    }
  }
  mark("done");
  std::this_thread::sleep_for(std::chrono::milliseconds(300));
  running.store(false);
  for (auto &t : readers) t.join();
  return 0;
}

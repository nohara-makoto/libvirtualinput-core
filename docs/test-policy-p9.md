# Test policy — p9_sdl_hotplug isolated fixture (review 8300979727)

`p9_sdl_hotplug` asserts an initial SDL pad count of 0 and then hotplugs two
virtual pads.  That precondition is an isolated rootless fixture with no
pre-existing input enumeration condition/device.  On a normal host/desktop with
physical or extra input devices, the test is environment-dependent and may
report `initial=1`.

Policy:
- The canonical fixture is a rootless environment with no pre-existing input
  enumeration condition/device; the test then creates/hotplugs its own virtual
  pads.
- If run outside that fixture and the operator explicitly sets
  `P9_SDL_HOTPLUG_ALLOW_SKIP=1`, the test prints a clear SKIP reason and exits
  77.  SKIP is not PASS and does not claim full-suite success.
- Product code is not changed to match environment results.  A low-cost
  isolated verification in an existing isolated environment is allowed, but a
  full-suite pass is not claimed from this environment-dependent test alone.

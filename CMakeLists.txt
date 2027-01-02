cmake_minimum_required(VERSION 3.16)
project(libvirtualinput VERSION 0.1.0 LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS ON)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

add_compile_options(-Wall -Wextra)

option(VI_SANITIZE "Enable AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
if(VI_SANITIZE)
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer)
  add_link_options(-fsanitize=address,undefined)
endif()

add_library(vi_shared STATIC
  src/shared/json.c
  src/shared/vi_proto.c
)
set_target_properties(vi_shared PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(vi_shared PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR}/src/shared
  ${CMAKE_CURRENT_SOURCE_DIR}/include
)

add_library(virtualinput SHARED src/client/virtualinput.c)
target_link_libraries(virtualinput PRIVATE vi_shared pthread)
set_target_properties(virtualinput PROPERTIES
  OUTPUT_NAME virtualinput
  VERSION ${PROJECT_VERSION}
  SOVERSION ${PROJECT_VERSION_MAJOR}
)

add_library(virtualinput_static STATIC src/client/virtualinput.c)
target_link_libraries(virtualinput_static PRIVATE vi_shared pthread)
set_target_properties(virtualinput_static PROPERTIES OUTPUT_NAME virtualinput)

add_library(vinput_preload SHARED src/preload/preload.c)
target_link_libraries(vinput_preload PRIVATE vi_shared dl pthread)
set_target_properties(vinput_preload PROPERTIES OUTPUT_NAME vinput-preload)

add_library(vinput_udev SHARED src/udev/udev_shim.c)
target_link_libraries(vinput_udev PRIVATE vi_shared dl pthread)
set_target_properties(vinput_udev PROPERTIES OUTPUT_NAME vinput-udev)
target_link_options(vinput_udev PRIVATE
  -Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/src/udev/libudev.sym)

install(TARGETS virtualinput virtualinput_static vinput_preload vinput_udev
  LIBRARY DESTINATION lib
  ARCHIVE DESTINATION lib
)
install(FILES include/virtualinput.h DESTINATION include)

enable_testing()
add_executable(test_json tests/unit/test_json.c)
target_link_libraries(test_json PRIVATE vi_shared)
add_test(NAME json COMMAND test_json)

add_executable(test_abi tests/unit/test_abi.c)
target_link_libraries(test_abi PRIVATE virtualinput_static vi_shared pthread)
add_test(NAME abi COMMAND test_abi)

add_executable(producer tests/integration/producer.c)
add_executable(mixed_producer tests/tools/mixed_producer.c)
add_executable(fs_probe tests/tools/fs_probe.c)
add_executable(fs_leak_test tests/tools/fs_leak_test.c)
add_executable(fd0_test tests/tools/fd0_test.c)
add_executable(uhid_test tests/tools/uhid_test.c)
add_executable(uhid_abi_test tests/tools/uhid_abi_test.c)
add_executable(uhid_stall_test tests/tools/uhid_stall_test.c)
add_executable(uhid_ping tests/tools/uhid_ping.c)
add_executable(uhid_concurrent_test tests/tools/uhid_concurrent_test.c)
add_executable(uhid_dup_test tests/tools/uhid_dup_test.c)
add_executable(uhid_open_n tests/tools/uhid_open_n.c)
add_executable(uhid_fd_test tests/tools/uhid_fd_test.c)
add_executable(uhid_discovery_test tests/tools/uhid_discovery_test.c)
add_executable(motion_producer tests/tools/motion_producer.c)
target_link_libraries(motion_producer PRIVATE virtualinput_static vi_shared pthread)
add_executable(motion_ff_play tests/tools/motion_ff_play.c)
add_executable(uhid_switch_producer tests/tools/uhid_switch_producer.c tests/upstream/switch_pro_pack.c)
target_include_directories(uhid_switch_producer PRIVATE tests/upstream)
target_link_libraries(uhid_switch_producer PRIVATE m)
add_executable(uhid_strict_producer tests/tools/uhid_strict_producer.c tests/upstream/switch_pro_pack.c)
target_include_directories(uhid_strict_producer PRIVATE tests/upstream)
target_link_libraries(uhid_strict_producer PRIVATE m)

# P11 kernel differential harness (real kernel hid-nintendo vs libvirtualinput).
add_executable(ff_kernel_capture tests/tools/ff_kernel_capture.c tests/upstream/switch_pro_pack.c)
target_include_directories(ff_kernel_capture PRIVATE tests/upstream)
target_link_libraries(ff_kernel_capture PRIVATE m)
add_executable(ff_consumer tests/tools/ff_consumer.c)

# P6 verification consumer (built for amd64 and i386 via the -m32 build dir).
add_executable(evdev_read_test tests/tools/evdev_read_test.c)
add_executable(persist_gamepad_producer tests/tools/persist_gamepad_producer.c)
add_executable(vinput_inject tests/tools/vinput_inject.c)
add_executable(t22l_producer tests/integration/t22l_producer.c)
add_executable(t22l_consumer tests/integration/t22l_consumer.c)
add_executable(t22k_producer tests/integration/t22k_producer.c)
add_executable(t22k_consumer tests/integration/t22k_consumer.c)
add_executable(t22j_producer tests/integration/t22j_producer.c)
add_executable(t22i_producer tests/integration/t22i_producer.c)
add_executable(t22i_consumer tests/integration/t22i_consumer.c)
add_executable(t22h_producer tests/integration/t22h_producer.c)
add_executable(t22h_consumer tests/integration/t22h_consumer.c)
add_executable(t22f_producer tests/integration/t22f_producer.c)
add_executable(t22f_consumer tests/integration/t22f_consumer.c)
add_executable(t22e_producer tests/integration/t22e_producer.c)
add_executable(t22e_consumer tests/integration/t22e_consumer.c)
add_executable(t22d_producer tests/integration/t22d_producer.c)
add_executable(t22d_consumer tests/integration/t22d_consumer.c)
add_executable(t22c_producer tests/integration/t22c_producer.c)
add_executable(t22c_consumer tests/integration/t22c_consumer.c)
add_executable(ff_rumble_test tests/integration/ff_rumble_test.c)
add_executable(t22b_producer tests/integration/t22b_producer.c)
add_executable(t22b_consumer tests/integration/t22b_consumer.c)
add_executable(t22a_producer tests/integration/t22a_producer.c)
add_executable(t22a_consumer tests/integration/t22a_consumer.c)
add_executable(uinput_ff_producer tests/integration/uinput_ff_producer.c)
add_executable(uinput_ff_consumer tests/integration/uinput_ff_consumer.c)
add_executable(uinput_ff_test tests/integration/uinput_ff_test.c)
target_link_libraries(uinput_ff_test PRIVATE virtualinput_static vi_shared pthread)
add_executable(kbm_uinput_producer tests/integration/kbm_uinput_producer.c)
target_link_libraries(kbm_uinput_producer PRIVATE virtualinput_static vi_shared pthread)
add_executable(persist_probe tests/integration/persist_probe.c)
add_executable(persist_producer tests/integration/persist_producer.c)
target_link_libraries(persist_producer PRIVATE vi_shared)
add_executable(uinput_persist_producer tests/integration/uinput_persist_producer.c)
add_executable(ff_test tests/integration/ff_test.c)
target_link_libraries(ff_test PRIVATE virtualinput_static vi_shared pthread)
add_executable(ff_kernel_timing_test tests/integration/ff_kernel_timing_test.c)
target_link_libraries(ff_kernel_timing_test PRIVATE virtualinput_static vi_shared pthread)
add_executable(lifecycle tests/integration/lifecycle.c)
target_link_libraries(lifecycle PRIVATE virtualinput_static vi_shared pthread)
target_link_libraries(producer PRIVATE virtualinput_static vi_shared pthread)

add_executable(uinput_producer tests/integration/uinput_producer.c)
target_link_libraries(uinput_producer PRIVATE virtualinput_static vi_shared pthread)

add_executable(fd_ops tests/integration/fd_ops.c)
target_link_libraries(fd_ops PRIVATE virtualinput_static vi_shared pthread)

add_executable(race tests/integration/race.c)
target_link_libraries(race PRIVATE virtualinput_static vi_shared pthread)

add_library(early SHARED tests/integration/early.c)
set_target_properties(early PROPERTIES OUTPUT_NAME early)

add_executable(slowread tests/integration/slowread.c)
add_executable(bench tests/integration/bench.c)

add_executable(jsread tests/legacy/jsread.c)
add_executable(evread tests/legacy/evread.c)

add_test(NAME p1_smoke
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_smoke.sh
)

add_test(NAME p1_uinput_smoke
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_uinput_smoke.sh
)

add_test(NAME p1_regression
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_regression.sh
)

add_test(NAME p1_fd_ops
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_fd_ops.sh
)

add_test(NAME p1_race
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_race.sh
)

add_test(NAME p1_multilib
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_multilib.sh
)

add_test(NAME p1_misc
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_misc.sh
)

add_test(NAME p1_bench
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_bench.sh
)

if(LIBVIRTUALHID_DIR)
  add_test(NAME p4_libvirtualhid
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p4_libvirtualhid.sh
  )
  set_tests_properties(p4_libvirtualhid PROPERTIES
    ENVIRONMENT "LIBVIRTUALHID_DIR=${LIBVIRTUALHID_DIR}"
  )
endif()

add_test(NAME p2_recovery
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_recovery.sh
)

add_test(NAME p2_inherit
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_inherit.sh
)

add_test(NAME p2_stability
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_stability.sh
)

add_test(NAME p2_evtest
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_evtest.sh
)

add_test(NAME p3_ff_t22l
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22l.sh
)
add_test(NAME p3_ff_t22k
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22k.sh
)

add_test(NAME p3_ff_t22j
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22j.sh
)

add_test(NAME p3_ff_t22i
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22i.sh
)
set_tests_properties(p3_ff_t22i PROPERTIES TIMEOUT 90)

add_test(NAME p3_ff_t22h
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22h.sh
)

add_test(NAME p1_container
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p1_container.sh
)

# P23 round 4: independent observer process regression and formal launcher
# config/FAIL-path test (no GPU/real desktop required).
# Register only when the test files and their runtime dependencies exist.
# Missing suites are reported with a reason and are NOT registered/PASS-claimed.
set(P23C_OBSERVER_TEST "${CMAKE_CURRENT_SOURCE_DIR}/tests/playwright/observer_process_test.py")
set(P23C_CONFIG_TEST "${CMAKE_CURRENT_SOURCE_DIR}/tests/oci/run_unified_config_test.sh")
if(EXISTS "${P23C_OBSERVER_TEST}" AND EXISTS "${P23C_CONFIG_TEST}"
   AND EXISTS "/usr/bin/python3" AND EXISTS "/bin/sh")
  add_test(NAME p23c_observer_process
    COMMAND /usr/bin/python3 "${P23C_OBSERVER_TEST}"
  )
  set_tests_properties(p23c_observer_process PROPERTIES TIMEOUT 120)
  add_test(NAME p23c_run_unified_config
    COMMAND /bin/sh "${P23C_CONFIG_TEST}"
  )
  set_tests_properties(p23c_run_unified_config PROPERTIES TIMEOUT 60)
else()
  message(STATUS "p23c tests not registered: required test file(s) and/or runtime dependencies missing "
                 "(observer_process_test.py and/or run_unified_config_test.sh); "
                 "these suites are intentionally not run and not PASS-claimed")
endif()

find_package(PkgConfig QUIET)
if(PkgConfig_FOUND)
  pkg_check_modules(SDL2 QUIET sdl2)
endif()

find_library(UDEV_LIBRARY NAMES udev)
find_library(EVDEV_LIBRARY NAMES evdev)
add_executable(dirlist tests/tools/dirlist.c)
add_executable(inotify_test tests/tools/inotify_test.c)
add_executable(inotify_mixed tests/tools/inotify_mixed.c)
add_executable(uinput_policy_test tests/integration/uinput_policy_test.c)
add_executable(lstat_test tests/integration/lstat_test.c)
add_executable(inotify_real tests/tools/inotify_real.c)
add_executable(inotify_lifecycle tests/integration/inotify_lifecycle.c)
add_executable(inherit_test tests/integration/inherit_test.c)
add_executable(stability_producer tests/integration/stability_producer.c)
add_executable(stability_consumer tests/integration/stability_consumer.c)
add_executable(evbit_test tests/integration/evbit_test.c)
if(UDEV_LIBRARY)
  add_executable(udevscan tests/tools/udevscan.c)
  target_link_libraries(udevscan PRIVATE ${UDEV_LIBRARY})
  add_executable(monitor_ref_test tests/tools/monitor_ref_test.c)
  target_link_libraries(monitor_ref_test PRIVATE ${UDEV_LIBRARY})
  # P9 diagnostic tool (not a regression test)
  add_executable(udev_dump tests/tools/udev_dump.c)
  target_link_libraries(udev_dump PRIVATE ${UDEV_LIBRARY})
  add_executable(monitor_fallback_test tests/tools/monitor_fallback_test.c)
  target_link_libraries(monitor_fallback_test PRIVATE ${UDEV_LIBRARY})
endif()
if(EVDEV_LIBRARY)
  add_executable(evdev_test tests/tools/evdev_test.c)
  target_include_directories(evdev_test PRIVATE /usr/include/libevdev-1.0)
  target_link_libraries(evdev_test PRIVATE ${EVDEV_LIBRARY})
endif()

if(UDEV_LIBRARY)
  add_test(NAME p2_udev
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_udev.sh
  )
  add_test(NAME p9_udev_off
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_udev_off.sh
  )
  add_test(NAME p9_udev_nobroker
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_udev_nobroker.sh
  )
  add_test(NAME p9_monitor_ref
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_monitor_ref.sh
  )
  add_test(NAME p9_monitor_fallback
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_monitor_fallback.sh
  )
endif()

add_test(NAME p2_dir
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_dir.sh
)

add_test(NAME p2_inotify
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_inotify.sh
)

if(PkgConfig_FOUND)
  pkg_check_modules(SDL3 QUIET sdl3)
endif()
add_test(NAME p2_mixed
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_mixed.sh
)
add_test(NAME p2_lifecycle
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_lifecycle.sh
)
add_test(NAME p2_fail
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_fail.sh
)

add_test(NAME p3_ff
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff.sh
)

add_test(NAME p3_ff_kernel_timing
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_kernel_timing.sh
)
set_tests_properties(p3_ff_kernel_timing PROPERTIES TIMEOUT 120)

add_test(NAME p3_policy
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_policy.sh
)

add_test(NAME p2_lstat
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_lstat.sh
)

add_test(NAME p2_inotify_real
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_inotify_real.sh
)

add_test(NAME p8_inotify
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p8_inotify.sh
)

# p3_ff_uinput: standard uinput FF handshake single-process E2E

add_test(NAME p3_ff_uinput
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_uinput.sh
)

add_test(NAME p3_ff_std
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_std.sh
)

add_test(NAME p4_stability
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p4_stability.sh
)

add_test(NAME p4_full
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p4_full.sh
)

add_test(NAME p5_persist
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p5_persist.sh
)

add_test(NAME p5_stage2
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p5_stage2.sh
)

# P5 stage-3: standalone Xorg + xf86-input-evdev integration (needs Xorg,
# xinput/xdpyinfo, the evdev input driver and the dummy video driver).
find_program(XORG_BIN NAMES Xorg PATHS /usr/lib/xorg)
find_program(XINPUT_BIN NAMES xinput)
find_program(XDPYINFO_BIN NAMES xdpyinfo)
find_file(EVDEV_DRV NAMES evdev_drv.so PATHS /usr/lib/xorg/modules/input)
find_file(DUMMY_DRV NAMES dummy_drv.so PATHS /usr/lib/xorg/modules/drivers)
# Fall back to the well-known Debian/Ubuntu paths if find_* missed them.
if(NOT XORG_BIN AND EXISTS /usr/lib/xorg/Xorg)
  set(XORG_BIN /usr/lib/xorg/Xorg)
endif()
if(NOT EVDEV_DRV AND EXISTS /usr/lib/xorg/modules/input/evdev_drv.so)
  set(EVDEV_DRV /usr/lib/xorg/modules/input/evdev_drv.so)
endif()
if(NOT DUMMY_DRV AND EXISTS /usr/lib/xorg/modules/drivers/dummy_drv.so)
  set(DUMMY_DRV /usr/lib/xorg/modules/drivers/dummy_drv.so)
endif()
if(NOT XDPYINFO_BIN AND EXISTS /usr/bin/xdpyinfo)
  set(XDPYINFO_BIN /usr/bin/xdpyinfo)
endif()
if(NOT XINPUT_BIN AND EXISTS /usr/bin/xinput)
  set(XINPUT_BIN /usr/bin/xinput)
endif()
message(STATUS "p5_xorg prereqs: XORG=${XORG_BIN} XINPUT=${XINPUT_BIN} XDPYINFO=${XDPYINFO_BIN} EVDEV=${EVDEV_DRV} DUMMY=${DUMMY_DRV}")
if(XORG_BIN AND XINPUT_BIN AND XDPYINFO_BIN AND EVDEV_DRV AND DUMMY_DRV)
  add_test(NAME p5_xorg
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p5_xorg.sh
  )
  set_tests_properties(p5_xorg PROPERTIES TIMEOUT 180)
endif()

add_test(NAME cargo
  COMMAND $ENV{HOME}/.cargo/bin/cargo test --locked -- --test-threads=1
)

add_test(NAME scm_rights_strict
  COMMAND $ENV{HOME}/.cargo/bin/cargo test --locked -p vinputd tests::scm_rights_strict -- --exact --test-threads=1 --ignored
)
set_tests_properties(scm_rights_strict PROPERTIES TIMEOUT 120)

add_test(NAME p3_ff_t22a
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22a.sh
)

add_test(NAME p3_ff_t22b
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22b.sh
)

add_test(NAME p3_ff_t22c
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22c.sh
)

add_test(NAME p3_ff_t22d
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22d.sh
)

add_test(NAME p3_ff_t22e
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22e.sh
)

add_test(NAME p3_ff_t22f
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p3_ff_t22f.sh
)

if(SDL3_FOUND AND CMAKE_SIZEOF_VOID_P EQUAL 8)
  add_executable(sdl3_test tests/tools/sdl3_test.c)
  target_include_directories(sdl3_test PRIVATE ${SDL3_INCLUDE_DIRS})
  target_link_libraries(sdl3_test PRIVATE ${SDL3_LIBRARIES})
  add_test(NAME p2_sdl3
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_sdl3.sh
  )
  add_test(NAME p9_sdl3_auto
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_sdl3_auto.sh
  )
  # P9 diagnostic tool (not a regression test)
  add_executable(sdl3_list tests/tools/sdl3_list.c)
  target_include_directories(sdl3_list PRIVATE ${SDL3_INCLUDE_DIRS})
  target_link_libraries(sdl3_list PRIVATE ${SDL3_LIBRARIES})
  # P10 motion test (SDL3)
  add_executable(motion_test3 tests/tools/motion_test3.c)
  target_include_directories(motion_test3 PRIVATE ${SDL3_INCLUDE_DIRS})
  target_link_libraries(motion_test3 PRIVATE ${SDL3_LIBRARIES} m)
  add_executable(switch_pro_sdl3_test tests/tools/switch_pro_sdl3_test.c)
  target_include_directories(switch_pro_sdl3_test PRIVATE ${SDL3_INCLUDE_DIRS})
  target_link_libraries(switch_pro_sdl3_test PRIVATE ${SDL3_LIBRARIES} m)
endif()

if(SDL2_FOUND AND CMAKE_SIZEOF_VOID_P EQUAL 8)
  add_executable(sdl_test tests/tools/sdl_test.c)
  target_include_directories(sdl_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl_test PRIVATE ${SDL2_LIBRARIES})
  add_test(NAME p2_sdl
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_sdl.sh
  )
  add_test(NAME p9_sdl_auto
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_sdl_auto.sh
  )
  add_executable(sdl_hotplug_test tests/tools/sdl_hotplug_test.c)
  target_include_directories(sdl_hotplug_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl_hotplug_test PRIVATE ${SDL2_LIBRARIES} virtualinput_static vi_shared pthread)
  add_test(NAME p9_sdl_hotplug
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_sdl_hotplug.sh
  )
  # P9 diagnostic tool (not a regression test)
  add_executable(sdl2_list tests/tools/sdl2_list.c)
  target_include_directories(sdl2_list PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl2_list PRIVATE ${SDL2_LIBRARIES})
  # E2E-5 Phase A diagnostic: raw SDL controller event logger
  add_executable(sdl_event_log tests/tools/sdl_event_log.c)
  target_include_directories(sdl_event_log PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl_event_log PRIVATE ${SDL2_LIBRARIES})
  add_executable(pad_rumble tests/tools/pad_rumble.c)
  target_include_directories(pad_rumble PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(pad_rumble PRIVATE ${SDL2_LIBRARIES})
  # GUI gamepad tester (standard SDL2 API; interactive diagnostic, not a regression test)
  # Requires SDL2_ttf headers and library; skipped when unavailable.
  if(PkgConfig_FOUND)
    # Debian ships SDL2_ttf.pc (capitalised); pkg-config names are
    # case-sensitive, so try the installed name first, then the
    # historical lowercase alias.
    pkg_check_modules(SDL2_TTF QUIET SDL2_ttf)
    if(NOT SDL2_TTF_FOUND)
      pkg_check_modules(SDL2_TTF QUIET sdl2_ttf)
    endif()
  endif()
  if(SDL2_TTF_FOUND)
    add_executable(gamepad_tester tests/tools/gamepad_tester.c)
    target_include_directories(gamepad_tester PRIVATE ${SDL2_INCLUDE_DIRS} ${SDL2_TTF_INCLUDE_DIRS})
    target_link_libraries(gamepad_tester PRIVATE ${SDL2_LIBRARIES} ${SDL2_TTF_LIBRARIES} m)
  endif()
  # P10 motion test (SDL2)
  add_executable(motion_test tests/tools/motion_test.c)
  target_include_directories(motion_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(motion_test PRIVATE ${SDL2_LIBRARIES} m)
  add_executable(motion_vary_test tests/tools/motion_vary_test.c)
  target_include_directories(motion_vary_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(motion_vary_test PRIVATE ${SDL2_LIBRARIES} m)
  add_executable(motion_multi_test tests/tools/motion_multi_test.c)
  target_include_directories(motion_multi_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(motion_multi_test PRIVATE ${SDL2_LIBRARIES} m)
  add_executable(switch_pro_sdl_test tests/tools/switch_pro_sdl_test.c)
  target_include_directories(switch_pro_sdl_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(switch_pro_sdl_test PRIVATE ${SDL2_LIBRARIES} m)
  add_executable(sdl_rumble_test tests/tools/sdl_rumble_test.c)
  target_include_directories(sdl_rumble_test PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl_rumble_test PRIVATE ${SDL2_LIBRARIES})
  add_executable(sdl_rumble_timeline tests/tools/sdl_rumble_timeline.c)
  target_include_directories(sdl_rumble_timeline PRIVATE ${SDL2_INCLUDE_DIRS})
  target_link_libraries(sdl_rumble_timeline PRIVATE ${SDL2_LIBRARIES})
endif()

if(EVDEV_LIBRARY)
  add_test(NAME p2_evdev
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p2_evdev.sh
  )
endif()

# P9: mixed-device classification (needs udev_dump + sdl2_list + sdl3_list)
if(UDEV_LIBRARY AND SDL2_FOUND AND SDL3_FOUND AND CMAKE_SIZEOF_VOID_P EQUAL 8)
  add_test(NAME p9_mixed
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_mixed.sh
  )
  add_test(NAME p10_motion_sdl
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p10_motion_sdl.sh
  )
endif()

# P10 Stage 2 additional regression (needs udev shim + SDL2 + ff_test)
if(UDEV_LIBRARY AND SDL2_FOUND AND CMAKE_SIZEOF_VOID_P EQUAL 8)
  add_test(NAME p10_stage2_regression
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p10_stage2_regression.sh
  )
  add_test(NAME p10_stage2_values
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p10_stage2_values.sh
  )
  add_test(NAME p10_switch_pro
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p10_switch_pro.sh
  )
  add_test(NAME p10_imu_axes
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p10_imu_axes.sh
  )
  add_test(NAME p26_motion_vary
    COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p26_motion_timing.sh
  )
endif()

# P10 Stage 3f: unmodified libvirtualhid (environment-dependent; SKIP if the
# adapter cannot be built).  Build with tests/upstream/build_libvirtualhid.sh.
add_test(NAME p10_stage3f
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/upstream/lvh_switch_pro_test.sh
)
set_tests_properties(p10_stage3f PROPERTIES SKIP_RETURN_CODE 77)

add_test(NAME p10_sdl342
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/upstream/p10_sdl342.sh
)
set_tests_properties(p10_sdl342 PROPERTIES SKIP_RETURN_CODE 77)

# P11 kernel differential (real kernel hid-nintendo vs libvirtualinput).
# Environment-dependent: SKIP (77) if /dev/uhid is not accessible.
add_test(NAME p11_ff_kernel_diff
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/ff_kernel_diff.sh
)
set_tests_properties(p11_ff_kernel_diff PROPERTIES SKIP_RETURN_CODE 77)

# P11 kernel differential comparator: synthetic abnormal-input acceptance test.
# Runs without special hardware; verifies the comparator rejects abnormal
# inputs (order reversal, missing stop, extra vibration, timing abnormality,
# invalid HID report, start-time mismatch).
add_test(NAME p11_ff_diff_abnormal
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/tools/ff_diff_compare_abnormal_test.py
)

# P11 mutation test: strict STOP/RMFF causality check is essential.
# With the check disabled (mutated comparator copy), the
# rmff_before_zero_report case must incorrectly pass.
add_test(NAME p11_ff_diff_mutation
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/tools/ff_diff_compare_mutation_test.py
)

# P11 upstream vibration validator/mutator self-contained test
# (synthetic switch/x360 logs; log-edit and environment mutations).
add_test(NAME p11_ff_upstream_validate_selftest
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/tools/p11_ff_upstream_validate_selftest.py
)

# P11 upstream vibration compatibility comparison: Switch Pro (UHID) vs
# Xbox360 (uinput FF) via unmodified libvirtualhid 53e1a949.
# Environment-dependent: needs the adapter probe, vinputd, SDL2 and
# /dev/uhid or /dev/uinput.  SKIP (77) when the environment is not usable.
add_test(NAME p11_ff_upstream_compare
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p11_ff_upstream_compare.sh
)
set_tests_properties(p11_ff_upstream_compare PROPERTIES SKIP_RETURN_CODE 77)

# P12 upstream vibration case-B proof of concept: standalone decode probe
# (no libvirtualhid link required; compiles from a single C++ source and runs
# kernel golden vectors, native HD-Rumble, legacy 2-motor conversion, and
# invalid report detection).  Runs without special hardware.
add_test(NAME p12_ff_caseb_probe
  COMMAND ${CMAKE_COMMAND} -E env "CXX=${CXX}" ${CMAKE_CURRENT_SOURCE_DIR}/tests/upstream/p12_ff_caseb_probe.sh
)
set_tests_properties(p12_ff_caseb_probe PROPERTIES TIMEOUT 60)

add_test(NAME p9_fs
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_fs.sh
)

add_test(NAME p9_fd0
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_fd0.sh
)

add_test(NAME p9_uhid
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid.sh
)

add_test(NAME uhid_abi
  COMMAND uhid_abi_test
)

add_test(NAME p9_uhid_stall
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid_stall.sh
)

add_test(NAME p9_uhid_concurrent
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid_concurrent.sh
)

add_test(NAME p9_uhid_dup
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid_dup.sh
)

add_test(NAME p9_uhid_fd
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid_fd.sh
)

add_test(NAME p9_uhid_disc
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_uhid_disc.sh
)

add_test(NAME p9_fs_leak
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/p9_fs_leak.sh
)

# P6 clean-room distribution import test (SKIPs 77 if no dist tarball is built).
add_test(NAME p6_dist_install
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/dist/install_dist.sh
)
set_tests_properties(p6_dist_install PROPERTIES SKIP_RETURN_CODE 77)

add_test(NAME p6_readme_quickstart
  COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/tests/dist/readme_quickstart.sh
)
set_tests_properties(p6_readme_quickstart PROPERTIES SKIP_RETURN_CODE 77)

# Environment-dependent tests: a prerequisite that is genuinely absent
# (docker / evtest / real /dev/input / libvirtualhid) makes the test exit 77,
# which CTest reports as SKIP (with the reason printed) rather than FAIL.
# A test that actually runs and fails still exits non-zero => FAIL.
foreach(t p1_container p2_evtest p2_fail p4_full)
  if(TEST ${t})
    set_tests_properties(${t} PROPERTIES SKIP_RETURN_CODE 77)
  endif()
endforeach()
if(TEST p2_sdl)
  set_tests_properties(p2_sdl PROPERTIES SKIP_RETURN_CODE 77)
endif()
if(TEST p2_sdl3)
  set_tests_properties(p2_sdl3 PROPERTIES SKIP_RETURN_CODE 77)
endif()
# ---- P17 Wayland input bridge (optional, default OFF) ----
# vinput-wayland depends on libwayland-client + libxkbcommon and is not
# part of the default build or the Xorg-oriented dist tarball.
option(VINPUT_WAYLAND "Build vinput-wayland Wayland input bridge" OFF)
if(VINPUT_WAYLAND)
  find_package(PkgConfig REQUIRED)
  pkg_check_modules(WAYLAND_CLIENT REQUIRED wayland-client)
  pkg_check_modules(XKBCOMMON REQUIRED xkbcommon)
  find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
  set(VI_WL_GEN_DIR ${CMAKE_CURRENT_BINARY_DIR}/wayland-gen)
  file(MAKE_DIRECTORY ${VI_WL_GEN_DIR})
  foreach(proto virtual-keyboard-unstable-v1 wlr-virtual-pointer-unstable-v1)
    add_custom_command(
      OUTPUT ${VI_WL_GEN_DIR}/${proto}.c ${VI_WL_GEN_DIR}/${proto}.h
      COMMAND ${WAYLAND_SCANNER} private-code ${CMAKE_CURRENT_SOURCE_DIR}/tools/wayland-protocols/${proto}.xml ${VI_WL_GEN_DIR}/${proto}.c
      COMMAND ${WAYLAND_SCANNER} client-header ${CMAKE_CURRENT_SOURCE_DIR}/tools/wayland-protocols/${proto}.xml ${VI_WL_GEN_DIR}/${proto}.h
      DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/tools/wayland-protocols/${proto}.xml
      VERBATIM)
  endforeach()
  add_executable(vinput-wayland
    tools/vinput_wayland.c
    ${VI_WL_GEN_DIR}/virtual-keyboard-unstable-v1.c
    ${VI_WL_GEN_DIR}/wlr-virtual-pointer-unstable-v1.c)
  target_include_directories(vinput-wayland PRIVATE ${VI_WL_GEN_DIR} ${WAYLAND_CLIENT_INCLUDE_DIRS} ${XKBCOMMON_INCLUDE_DIRS})
  target_link_libraries(vinput-wayland PRIVATE ${WAYLAND_CLIENT_LIBRARIES} ${XKBCOMMON_LIBRARIES})
  install(TARGETS vinput-wayland RUNTIME DESTINATION bin)

  # Test clients (built only with the option; not installed). The
  # wl_test_client protocol XMLs come from the wayland-protocols package;
  # skip the client (never the bridge) when they are unavailable.
  pkg_get_variable(WAYLAND_PROTOCOLS_PKGDATADIR wayland-protocols pkgdatadir)
  set(VI_WL_TEST_PROTO_OK TRUE)
  foreach(reqxml stable/xdg-shell/xdg-shell unstable/pointer-constraints/pointer-constraints-unstable-v1 unstable/relative-pointer/relative-pointer-unstable-v1)
    if(NOT EXISTS ${WAYLAND_PROTOCOLS_PKGDATADIR}/${reqxml}.xml)
      set(VI_WL_TEST_PROTO_OK FALSE)
    endif()
  endforeach()
  if(VI_WL_TEST_PROTO_OK)
  set(VI_WL_TEST_PROTO_SRCS "")
  set(VI_WL_TEST_PROTO_HDRS "")
  foreach(pair "xdg-shell:stable/xdg-shell/xdg-shell"
              "pointer-constraints-unstable-v1:unstable/pointer-constraints/pointer-constraints-unstable-v1"
              "relative-pointer-unstable-v1:unstable/relative-pointer/relative-pointer-unstable-v1")
    string(REPLACE ":" ";" pair_list ${pair})
    list(GET pair_list 0 proto_flat)
    list(GET pair_list 1 proto_path)
    add_custom_command(
      OUTPUT ${VI_WL_GEN_DIR}/${proto_flat}.c ${VI_WL_GEN_DIR}/${proto_flat}.h
      COMMAND ${WAYLAND_SCANNER} private-code ${WAYLAND_PROTOCOLS_PKGDATADIR}/${proto_path}.xml ${VI_WL_GEN_DIR}/${proto_flat}.c
      COMMAND ${WAYLAND_SCANNER} client-header ${WAYLAND_PROTOCOLS_PKGDATADIR}/${proto_path}.xml ${VI_WL_GEN_DIR}/${proto_flat}.h
      DEPENDS ${WAYLAND_PROTOCOLS_PKGDATADIR}/${proto_path}.xml
      VERBATIM)
    list(APPEND VI_WL_TEST_PROTO_SRCS ${VI_WL_GEN_DIR}/${proto_flat}.c)
    list(APPEND VI_WL_TEST_PROTO_HDRS ${VI_WL_GEN_DIR}/${proto_flat}.h)
  endforeach()
  add_executable(wl_test_client tools/wl_test_client.c ${VI_WL_TEST_PROTO_SRCS} ${VI_WL_TEST_PROTO_HDRS})
  target_include_directories(wl_test_client PRIVATE ${VI_WL_GEN_DIR} ${WAYLAND_CLIENT_INCLUDE_DIRS})
  target_link_libraries(wl_test_client PRIVATE ${WAYLAND_CLIENT_LIBRARIES})
  endif()
  pkg_check_modules(X11CLIENT QUIET x11)
  if(X11CLIENT_FOUND)
    add_executable(x11_test_client tools/x11_test_client.c)
    target_include_directories(x11_test_client PRIVATE ${X11CLIENT_INCLUDE_DIRS})
    target_link_libraries(x11_test_client PRIVATE ${X11CLIENT_LIBRARIES})
  endif()
endif()

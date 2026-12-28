# ビルド手順 (P6 B6)

## 必要環境

- C: C11 コンパイラ (gcc/clang)、CMake ≥ 3.16、Ninja。
- Rust: stable (≥ 1.100)、`x86_64-unknown-linux-musl` ターゲット (配布用)。
- 任意: libevdev-dev, libudev-dev, libsdl2-dev, libsdl3-dev (試験用)。
- 32-bit 試験: gcc-multilib (libudev/SDL2 の 32-bit は任意)。

## C ライブラリ / preload / udev shim

```bash
cmake -S . -B build -G Ninja
cmake --build build
ctest --test-dir build --output-on-failure
```

成果物: `build/libvirtualinput.so*`, `.a`, `libvinput-preload.so`, `libvinput-udev.so`。

## Rust (vinputd / vinputctl)

```bash
cargo build --locked                 # debug
cargo build --locked --release       # release (glibc)
cargo build --locked --release --target x86_64-unknown-linux-musl   # 配布用 musl static
cargo test --locked -- --test-threads=1
```

## 配布物

```bash
./scripts/make_dist.sh               # -> dist/libvirtualinput-0.1.0-linux-amd64.tar.gz
```

tar.gz には bin/lib/include/scripts/examples/doc と MANIFEST.txt・VERSION・BUILD-INFO.txt が
含まれる。i386 クライアント libs は `lib/i386/` に同梱 (amd64 と別ディレクトリ)。
導入 (非特権) は [distribution.md](distribution.md) / README Quick Start を参照:

```sh
tar xf dist/libvirtualinput-0.1.0-linux-amd64.tar.gz
cd libvirtualinput-0.1.0-linux-amd64 && sha256sum -c MANIFEST.txt
./scripts/install.sh --user
```

クリーンルーム導入試験: `ctest -R p6_dist_install` (tarball が無い場合は SKIP)。

## 32-bit

```bash
cmake -S . -B build32 -G Ninja \
  -DCMAKE_C_FLAGS=-m32 -DCMAKE_EXE_LINKER_FLAGS=-m32 -DCMAKE_SHARED_LINKER_FLAGS=-m32
cmake --build build32
VINPUT_BUILD_DIR="$PWD/build32" tests/integration/p3_ff_t22a.sh
VINPUT_BUILD_DIR="$PWD/build32" tests/integration/p3_ff_t22d.sh
VINPUT_BUILD_DIR="$PWD/build32" tests/integration/p3_ff_t22k.sh
```

## ASan / UBSan / LSan

```bash
cmake -S . -B build-san -G Ninja -DVI_SANITIZE=ON
cmake --build build-san
ASAN=$(gcc -print-file-name=libasan.so)
VINPUT_BUILD_DIR="$PWD/build-san" VINPUT_LD_PRELOAD_PREFIX="$ASAN" \
  ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=halt_on_error=1 \
  tests/integration/p1_smoke.sh
# リーク検査: ASAN_OPTIONS=detect_leaks=1: (末尾コロン必須)
```

## クリーンビルド / インストール

```bash
rm -rf build && cmake -S . -B build -G Ninja && cmake --build build
cmake --install build --prefix /tmp/vi-install
# 導入済み成果物で動作確認 (docs/distribution.md 参照)
```
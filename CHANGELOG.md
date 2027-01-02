# Changelog

本ファイルは libvirtualinput の変更履歴。版は [distribution.md](docs/distribution.md) の版管理に従う。

## [v0.1.0] — Public Core Release (2026-12-17)

- Core v0.1.0 public release target: `vinputd`, `vinputctl`, `libvinput-preload`,
  `libvinput-udev`, `libvirtualinput` C ABI, amd64/i386 client libraries, and
  standard/wayland tarballs. Product build reference `32d5402`; the official
  release dist is rebuilt from a clean worktree at the final master commit and
  compared to the 32d5402 binaries.
- Verification: ctest 81 PASS / 2 SKIP / 0 FAIL (83 total; p10_stage3f/p10_sdl342
  are prerequisite-gated, separate harness 12/12 PASS), cargo 115 passed /
  0 failed / 1 ignored, build32 12/12, ASan/UBSan p1_smoke PASS, robustness 6/6,
  independent FFmpeg NVENC durability 6h30m24s / exit 0 / OOM false (766 monitor
  samples, no gaps >35s, no non-empty xid/errlog, no Device Lost/OOM/Killed;
  frame count/throughput/FD not logged/sampled), provenance 88/88, readiness
  37/0/0/0, SHA256SUMS 64 entries at the last recorded run.
- Maturity: A Core GO (public/tarball); B Xorg reference/evaluation only
  (final `p5_xorg` rerun for product declaration); C Wayland/Labwc RC3
  preview/experimental (native Moonlight reception not measured in this
  document, not stable); D Steam/gaming experimental only (no formal
  Steam/Proton/Sunshine compatibility; P13c L4/Moonlight real comms
  BLOCKED/-0, P14 LED unverified). Core publication is not deliberately
  delayed by B/C/D.
- Public release scope: this public core is a curated, history-less snapshot;
  the private master is not copied wholesale. Public main
  `3fa60f38ea6fcf94dae4358547eb1fc0b719e52e`; v0.1.0 tag
  `707b364ea9eca147a0155507ab142d0a6fc0e4ac` unchanged.  The separate AIO
  demo OCI package
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  is public; an empty-authfile anonymous pull succeeded with image ID
  `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  amd64/linux, 38 layers, and equal config/labels/ordered diffIDs to the
  fixed image.  OCI public TRUE; anonymous pull ATTESTED.  This Core
  repository is distributed via the v0.1.0 GitHub Release tarballs and makes
  no separate OCI package claim.  See `docs/public-release-audit.md`.
- Known/manual items: Moonlight real stream/input/audio/FF/motion/reconnect/
  restart/high modes are MANUAL TEST REQUIRED; P13c L4/real communication and
  P14 LED output are BLOCKED/unverified; the independent FFmpeg durability is not
  Sunshine/Moonlight real delivery. See `docs/known-limitations.md` and
  `docs/rc3-manual-acceptance.md`.
- Public docs/templates/notices added: README (EN/JA), THIRD-PARTY-NOTICES,
  CONTRIBUTING, SECURITY, issue/PR templates, architecture/quick-start/supported
  environments/C ABI/unprivileged OCI/Sunshine/Moonlight/known limitations/
  roadmap/branch strategy.

## [Unreleased] / current public sync

### 現在の公開状態 (current public status)
- Public core main `3fa60f38ea6fcf94dae4358547eb1fc0b719e52e`; v0.1.0 tag
  `707b364ea9eca147a0155507ab142d0a6fc0e4ac` unchanged.  The public repo is
  a curated snapshot; private history is not copied wholesale.  The sync
  inventory is retained in the private ledger, not in this public document.
- The separate AIO demo OCI package
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  (source: https://github.com/nohara-makoto/libvirtualinput-aio-demo)
  is public (anonymous pull ATTESTED; image ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  amd64/linux, 38 layers, equal config/labels/ordered diffIDs to the fixed
  image).  This Core repository is distributed via the v0.1.0 GitHub Release
  tarballs and makes no separate OCI package claim.  Public source URLs:
  https://github.com/nohara-makoto/libvirtualinput-core and
  https://github.com/nohara-makoto/libvirtualinput-aio-demo
- glibc 最小値を `docs/distribution.md` に記載: 最大 GLIBC は
  libvirtualinput 2.14 / libvinput-udev 2.34 / libvinput-preload 2.38
  (build baseline 2.41)。
- 公開向け compatibility summary `docs/public-compatibility-summary.md` を追加。
  `doc/compatibility.md` / `doc/public-release-audit.md` の内部環境情報を除外し、
  P22/C2 対応表と残作業（物理 MANUAL、環境不足、NSS 復元可能性等）を
  公開可能な形で要約。`make_dist.sh` の doc コピー一覧に追加。

### リリース準備 (Stage 59-60: Labwc版Wayland OCI)
- Labwc 0.8.3 ベースの最小Waylandデスクトップ候補を追加
  (examples/oci/wayland-candidate/Containerfile.wayland-labwc)。
  Rootless XWayland、起動時生成の動的アプリメニュー、診断スクリプト同梱。
- entrypoint堅牢化: broker応答確認付き永続プロファイル生成
  (上限付きリトライ/明示エラー)、CSRF許可オリジンのenv生成、
  LABWC_OUTPUT_MODEによる出力解像度指定。720p/1024x576/1080p60 の
  変更は実測済み。1440p/4K/120Hz の動的変更は最終RC2では未実証
  (実験機能として扱い、正式な実測主張には含めない)。
- 音声配線修正: audio_sink固定による無音問題を解消し、
  ALSA→Pulse接続(libasound2-plugins/asound.conf)を追加。
- クリーンビルド回帰: ctest 83件 (79 PASS/4 SKIP)、cargo test 115 PASS、
  32bitスポット試験 PASS、ASanスモーク PASS、配布物導入試験 PASS。
- RC2 再構築/ビルド固定:
  - bc1c7f1: wayland dist のディレクトリ検出を find 方式に修正、
    uninstall の current 切替、variant/uninstall 試験を追加。
    クリーンビルドで p6 11/11、README Quick Start 6/6、
    variant/uninstall 12/12 PASS。standard/wayland tarball は
    187/188 entries、BUILD-INFO `bc1c7f1`/`dirty=no`。
  - a3f890f: `examples/oci/build-rc2.sh` と
    `Containerfile.wayland-labwc` の `BASE_IMAGE` 化。
  - 5b9bfab/b6c81f0: gamepad_tester は SDL2_ttf が無い場合の
    既存ビルド利用、BuildKit 向けのグローバル `ARG` 化。
  - 4ff1b6d/83c2d90: RC2 は再ビルドした patched Sunshine
    (`75a0eb34636da4ee5c91c8e05188bb066c40635b37ee3fe04fdb154183c9ccd2`,
    47,466,232 bytes) を使用 (RC1 の旧 132MB 版とは別)。
  - a042645: wayland tarball と RC2 イメージの主要バイナリ SHA256
    一致、base/RC2 の image ID/digest、BUILD-INFO の
    `git_commit`/`git_dirty=no` を検証。RC2 image ID
    `1f370373fcbc27334654c484dce241bac97b431d3d5480d83aa4cce37e02514f` /
    digest `sha256:bb57108314d664753b21148e3f27c22108dcccac7c4121563f5c3fd98c874b30`。
  - RC2 は a042645 からビルドし、BUILD-INFO/バイナリ/Sunshine の
    一致を確認。final commit (docs/証跡のみ) からの再ビルドは
    release 手続きで実施し、バイナリ同一を SHA で確認する。
  - d138c81: `make_dist` が gitignore された patched Sunshine
    (`examples/oci/wayland-candidate/sunshine-p13ext`) を tarball から
    除外。クリーンビルドの dist は standard 1,210,701 / wayland
    1,225,703 bytes、188/189 entries (build-rc2.sh 追加分)、
    BUILD-INFO `d138c81`/`dirty=no`、sunshine-p13ext なし。p6 11/11、
    README Quick Start 6/6、variant/uninstall 12/12 PASS。RC2 は
    release 手続きでこの clean tarball から再ビルドする
    (a042645 の image は pre-clean tarball 由来だが、アプリ/
    BUILD-INFO/Sunshine は同一)。
- 最終再実行 (54ce688): ctest 81/2 (p6 込み)、cargo 115/1 + ignored
  PASS、p6 11/11、README 6/6、variant 12/12、32bit 11/11、ASan
  p1_smoke PASS、p5_xorg 14/14 PASS (隔離 dummy)、
  P11 OCI 15/15、P18 install-switch PASS。P17 は当初の final 再実行で
  SDL gamepad simultaneous が `SDL_NumJoysticks=0` になったが、原因は
  テストハーネス (build/ に uhid_switch_producer が無く build-wayland
  版を使っていなかった、runner が /dev/uhid・/dev/uinput と input
  group を渡していなかった)。5c23296 でハーネスを修正し full P17 PASS
  (SDL gamepad simultaneous OK、DS5 PASS)。製品コード/RC2 は無変更。
  独立診断で SDL2 が Switch Pro を NUM_JOYSTICKS=1 (hidapi on/off、
  preload-only) で列挙することを確認。追加の SDL2/SDL3 列挙回帰
  (run_sdl_enum_test.sh, sdl_enum_test.c, Dockerfile の SDL3 ランタイム)
  は 16/16 PASS: no-pad 0、Switch Pro hidapi on/off/preload-only、
  SDL 初期化後接続 0->1、ホットプラグ 1->0->1、DS5 単独 (DualSense)、
  複数 2+、SDL3 のボタン/軸/accel/gyro/FF/イベント。i386 SDL2 列挙は
  テストイメージに i386 SDL2 ランタイムが無く未実施 (32bit ctest
  11/11 は別途 PASS)。final commit から clean dist/RC2 を再ビルドし、
  image/rootfs/SBOM ハッシュを再記録する。
- 配布物/Git 整理 (final3): final3 dist/RC2 (28b32d9) の tarball/
  RC2 manifest/SBOM/PROVENANCE/logs を
  `/path/to/artifacts/v0.1.0-28b32d9/` に永続保全。release/ の
  旧 7fc99a9 tarball/SHA 和と p17/p18 の古い結果は Git 追跡から外し
  archive/ へ (公開対象外)。final3 SBOM は rootfs 21,413 components
  (重複 0) + app/core supplements + per-crate Rust SBOMs + tarball
  MANIFESTs、syft の ELF coverage 0 を記録。release/ は README のみ。
- SBOM/ライセンス/証跡: `licenses/` に syft の
  rootfs SBOM (21,413 components) とアプリ本体 supplement、
  cargo-cyclonedx のクレート別 SBOM、ライセンス全文、
  `upstream-and-patches.md`、`night-monitor-labwc8.log` (72 samples,
  2026-12-15T15:54:23Z–21:54:52Z, すべて running) を追加。
  RC2 の 6h/4K/120Hz は未取得であり、labwc8 ログを RC2 に流用しない。


### 追加 (P11 上流振動比較の品質保証監査)
- 比較表生成: 固定比較表を廃止し、実測ログから比較表と合否判定を生成する
  `tests/tools/p11_ff_upstream_validate.py` (timeline 構造検証、switch 0x10 raw
  レポートの kernel フレーム配置デコード検証、x360 コールバック完全一致検証、
  switch の既知 max 集約挙動の cb 整合検証を含む)。
- ミューテーション試験: `tests/tools/p11_ff_upstream_mutate.py` (amplitude,
  swap, drop_callback, drop_stop, sdl_error) と環境指定 (bad_device,
  adapter_exit) で、validator FAIL と期待理由が出ることを検証。
- 自己完結テスト: `tests/tools/p11_ff_upstream_validate_selftest.py`
  (合成ログによる全 mutation 試験、ctest 登録)。
- 上流 53e1a949 再ビルド: `tests/upstream/build_libvirtualhid_p11.sh` (SHA
  `53e1a949fc0784af716b782ddfa6c647cafd1f05` 固定、`gamepad_adapter` 出力パス表示)。

### 修正 (P11 上流振動比較の品質保証監査 第3 段)
- validator: 明示停止 (stop-during) の因果関係を strict に検証 (ゼロは
  STOP 時刻以上・STOP 時刻+50ms 以内・CLOSE_BEGIN 未満、STOP 時点で
  振動、ゼロ到達後の非ゼロ復帰禁止)。開始遅延は t 以降・t+50ms 以内。
  比較表に各経路の開始遅延・振動時間・停止遅延を追記。
- `tests/tools/sdl_rumble_timeline.c`: CLOSE_BEGIN を
  `SDL_GameControllerClose()` の直前に記録。
- selftest: シナリオを「STOP 前ゼロ (970ms)」「CLOSE 以降ゼロ
  (1030ms)」「自然終了ゼロ (5000ms)」「single-4000 開始遅延
  (3990ms)」「停止後再非ゼロ」に変更。raw report/callback 期待値は
  固定値化 (validator の TABLE/expected_sides/expected_cb 未使用)。
- compare script: 実 /dev/uhid・/dev/uinput の存在要求を撤去。
- validator: 固定試験仕様 (CASE_SPEC: ケース名・順序・要求 lo/hi・
  要求 dur) を定義し、Switch / Xbox360 双方の実測ログを照合する。
  stop-during の STOP 要求時刻 (CALL t + 1000 ms ± TOL) と、
  stop-during 以外の STOP を検証。CALL 行に lo/hi がない
  (single-4000 / stop-during の短い CALL) は FAIL。
- `tests/tools/sdl_rumble_timeline.c`: single-4000 と stop-during の
  CALL 行にも要求振幅 (lo=30000 hi=30000) を記録するよう変更。
- selftest: base 合成ログの single-4000 / stop-during CALL に行
  lo/hi を記録するよう変更。シナリオ `case_spec_amplitude` (要求
  lo/hi を 6554→7372 に変更、callback は整合) と
  `case_spec_short_call` (single-4000 の CALL から lo/hi を省略)
  を追加。
- `tests/upstream/build_lvh_rumble_compare_probe.sh`: stamp 保存形式
  (bare sha256 hex) と比較形式を一致させ、stamp 欠落時はキャッシュを
  無効化。

### 修正 (P11 上流振動比較の品質保証監査 第2 段)
- validator: timeline.rc を必須化 (rc=0 を要求)、CLOSE_BEGIN (consumer close
  record) を必須化 (close を明示 STOP の代替として認めない)、
  各非ゼロ振動ケースのゼロ callback を自然終了 (t+dur) または明示
  STOP 時刻 (stop-during) に TOL=50ms 以内であることを要求 (自然終了前
  のゼロは FAIL)、比較表を観測値のみ (start ms / stop ms 列追加)。
- `tests/tools/p11_ff_upstream_validate_selftest.py`: 自己完結合成ログ試験に
  停止時刻・CLOSE_BEGIN・timeline.rc 必須と新規異常シナリオ
  (drop_x360_stop, drop_switch_stop, single_4000_ends_early,
  zero_mid_case, stop_during_no_stop, stop_during_natural,
  stop_during_closed, missing_timeline_rc) を追加。
- `tests/tools/sdl_rumble_timeline.c`: consumer close 記録
  (`CLOSE_BEGIN close t=... rc=0`) を追加。
- `tests/upstream/build_lvh_rumble_compare_probe.sh`: 上流 53e1a949 から
  `lvh_rumble_compare_probe` の再現ビルドを追加。

### 修正 (P6 最終レビュー)
- インストーラー: イミュータブル版別ディレクトリ、同一成果物は冪等 (検証+終了)、
  別成果物の同一 id 上書き拒否 (—force 削除)、予約名/シンボリックリンク拒否、並列ロック。
- アンインストーラー: マーカー内容検証、非管理エントリ保護、稼働版 (実行中プロセス) 削除拒否。
- vinputctl run: LD_PRELOAD をコロン+空白で分割、canonical path で重複排除 (別名/シンボリックリンク)、
  異なる版の preload 混在拒否。
- 導入試験: A/B 共存・A→B→A 起動・稼働版再インストール (inode/SHA 不変)・稼働版削除拒否・
  非管理保護・失敗復旧・amd64+i386 同時接続・vinputctl run roundtrip・preload 実パス+SHA・
  実行件数。必須バイナリ欠落は FAIL (誤 SKIP 廃止)。11/11 PASS。
- OCI: debian:trixie (GLIBC_2.38 要求 > bookworm 2.36)、install --prefix /opt でパス整合、
  capless・sunshine.conf・PipeWire・PID1 シグナル/回収・必須プロセス死亡で非ゼロ終了。
- Sunshine 例: PID+開始時刻+exe で同一性確認 (PID 再利用で無関係プロセスを停止しない)。

### 修正 (P6 レビュー対応)

- **Git 管理漏れ**: `.gitignore` の `dist/` を `/dist/` に固定し `tests/dist/install_dist.sh` を追跡。
- **インストーラー安全性**: 不正/空/traversal の deploy id 拒否、MANIFEST 事前検証・事後検証、
  `.artifact-id` による同一成果物冪等/別成果物拒否、原子的入替と失敗時ロールバック、
  `--link-current` 明示時のみ current 切替。アンインストーラーは管理マーカー確認・非シンボリックリンク限定。
- **版管理**: `VERSION` を deploy id (`<version>-<sha>[-dirty]`) 化、BUILD-INFO に完全 SHA/dirty/ELF ABI 記録。
- **vinputctl run**: `--socket PATH` と `--socket=PATH` 両対応、グローバル `--socket`、不明/不正オプション拒否、
  preload 不在時のエラー。
- **i386 配布**: `lib/i386/` に 32-bit クライアント libs、単一 amd64 broker への amd64+i386 同時接続を実証。
- **examples**: Sunshine の state 保持・PID 同一性・準備完了・逆順停止、OCI runtime/build 分離・PID1 シグナル、
  k8s port-forward と Moonlight ストリーミングの区別。
- **QA**: `_broker_guard.sh` のロック所有権・タイムアウト時失敗。

### 追加 (P6 配布・導入品質)

- **配布物 tar.gz**: `scripts/make_dist.sh` が `dist/libvirtualinput-<VERSION>-linux-amd64.tar.gz`
  を生成 (bin/lib/include/scripts/examples/doc + MANIFEST.txt/VERSION/BUILD-INFO.txt)。
- **非特権インストーラー**: `scripts/install.sh` (`--user`/`--prefix`/`--link-current`,
  版単位配置・再インストール・無断切替なし) と `scripts/uninstall.sh` (管理ファイルのみ削除)。
- **標準起動インターフェース**: `vinputctl run` に `--socket`/`--real-input`/`--no-udev` を追加
  (既存 LD_PRELOAD 維持・preload 二重ロード防止・udev shim 制御)。
- **導入試験**: `tests/dist/install_dist.sh` (ctest `p6_dist_install`) がクリーンルームで
  MANIFEST 検証→非特権インストール→broker→doctor→persist→producer/consumer→
  installed-preload ロード確認→uninstall→reinstall を実行。
- **設定例**: `examples/systemd`, `examples/oci`, `examples/kubernetes`,
  `examples/sunshine-xorg` (非特権・Restricted PSS 目標)。
- **設計文書**: `docs/p6-distribution-design.md`。
- **QA**: `_broker_guard.sh` が Cargo.toml/Cargo.lock も検知し mkdir ロックで並列競合を回避、
  再ビルド後 SHA256 を記録。

## [0.1.0] - 2026-12-03

初回公開リリース (pre-release)。

### 追加

- **P0 上流抽出**: Selkies (pinned SHA) の addons 抽出・baseline。
- **P1 コア**: `vinputd` (Rust, AF_UNIX/SOCK_SEQPACKET, JSON v1)、§6 C ABI
  (`libvirtualinput.so`/`.a`)、`libvinput-preload.so` (libc interposer)、
  `libvinput-udev.so` (libudev shim)、`vinputctl`。
- **P2 発見と互換性**: udev 列挙・monitor、`/dev/input` 仮想ディレクトリ、inotify 混在、
  SDL2/SDL3、libevdev、1000 lifecycle、障害分離。
- **P3a API FF**: `ff_upload`/`ff_play`/`ff_erase`/`ff_gain`、feedback FD、`FF_RUMBLE`。
- **P3b uinput FF**: `p3_ff_uinput`、`p3_ff_std`、`UI_BEGIN/END_FF_UPLOAD/ERASE`、`EV_UINPUT`、`EV_FF`。
- **P4 統合**: 無改修 libvirtualhid gamepad_adapter + FF/入力配送、stability、soak。
- **P5 拡張**:
  - 段階1: 永続論理デバイス（keyboard/mouse-rel/mouse-abs）と固定パス、所有権/寿命分離。
  - 段階2: 無改修相当 uinput producer の `VINPUT_PERSIST=1` attach、切断解放、再接続で同一 consumer FD。
  - 段階3: 無改修 Xorg + xf86-input-evdev 統合 (LXC)、無改修 Sunshine attach、人間実機で Moonlight 映像/キーボード/マウス PASS。
  - 段階4: キーボード状態管理（重複押下抑制・`value=2` は Xorg オートリピートに委譲・遷移のみ配送）を永続デバイスに適用。動的デバイスは P4 後方互換を維持。

### 修正

- 全キー 1..766 を広告するキーボードのゲームパッド誤判定 (P5 段階3)。
- 正準キーボード能力が実 libvirtualhid 広告の部分集合で attach 不能だった件 (P5 段階3)。
- コンパイラ警告 (cargo/gcc とも 0 件)。
- 32-bit ビルドの `udevscan`/`sdl_test` を 64bit 限定に (CMake 堅牢化)。
- `fd_ops` 試験を押下/解放の遷移に修正 (stage4 重複押下抑制で同一 `value=1` 連続が配送されなくなったため)。

### 既知の制限

- Wayland / 完全 udev 互換 / systemd-logind 仮想化 / LXC・Docker イメージ配布は未対応 (後続)。
- 実 `/dev/uinput`・物理入力への依存、ホスト権限拡張、Sunshine/Xorg 改修による回避はしない。
- i386 `fd_ops` の dup'd FD 未配送 (32bit 固有、64bit は PASS)。
- SDL2/SDL3 列挙は実 `/dev/input` または完全 udev シムが必要 (非特権 LXC では環境依存 FAIL)。
- 動的ゲームパッド・FF の実機同時試験は後日 (未確認)。
- セキュリティ境界は悪意あるホスト/管理者に対するものではない。

### 試験

- amd64 `ctest` 42/48 (6 件は環境依存)、`cargo` 39 passed + 1 ignored。
- i386 build/主要試験 PASS、ASan+UBSan 10 PASS、LSan 5 PASS。
- 詳細は [compatibility.md](docs/compatibility.md)。

## 最終追加 (final3 / 28b32d9, 2026-12-17)

- P10: stage3f PASS (未変更 70f9843、forward/reverse)。sdl342 は SDL
  3.4.2 再構築後 accel 6/6 PASS / gyro 6/6 FAIL (zero gyro events) で
  未 PASS (ctest 既定 SKIP は残課題)。
- P2 Core: p9/p11 22/22 PASS。32bit 11/11、ASan p1_smoke、p5_xorg
  14/14、P11 OCI 15/15、P18 PASS は既存記録。TSAN/loom/専用不正 IPC
  ファジングは未実施。
- 解像度/120Hz: 7/7 サーバー側 PASS (クライアント無し、4K120 も
  サーバー側のみ)。Xwayland/Vulkan/GL は未計測。
- RC2 イメージ: `/opt/sunshine-patched/assets` 欠落、47MB Sunshine の
  Wayland OFF、NVIDIA CUDA ユーザー空間 libs 欠落。Wayland 配信/
  NVENC の出荷構成は RC3 再ビルドが必要。6h ソーク/マトリクスは
  132MB Wayland 対応バイナリ + assets + ホスト CUDA libs を補った
  スタック/ソーク (RC2 の 47MB バイナリそのものではない)。
- provenance 検証: 53 PASS / 1 FAIL (assets 欠落) / 1 SKIP (ライブログ
  未列挙)。secret scan: 実秘密なし (test-only dummy PIN/generic 誤検出)。
- リリース自動化 dry-run: clean 後に PASS 23 / SKIP 5 / FAIL 0、
  公開処理なし。GitHub Actions に release/tag/publish 自動化なし。
- 6h ソーク: 開始 ~2026-12-17T02:17Z、5 分間隔/6h/50MiB 上限で
  監視中/完了後にログ `artifacts/logs/rc2-soak-monitor.log` を集計。


- SDL 3.4.2 ジャイロ: ジャイロのみ/加速度0 は 3.2.10/3.4.2 とも 0/events=0
  （ハーネス）。accelZ 追加の複合ケースは両版 12/12 PASS。p10_sdl342 の
  ハーネス修正（accelZ 追加/gyroZ 符号）で 3.4.2/3.2.10 とも 12/12 PASS。
  製品/SDL の回帰ではない。accel/gyro/rumble の coverage は維持。
- ctest: デフォルト 81 PASS/2 SKIP/0 FAIL（前提パス未設定）。VINPUT_SDL342_DIR
  指定で 81 PASS/1 SKIP (p10_stage3f)/0 FAIL、p10_stage3f は 70f9843 adapter
  指定で PASS。実効 82/82（前提充足）。p10_sdl342 はハーネス修正後 12/12。

## Unreleased / RC3 prep (2026-12-17)
- `build-patched-sunshine.sh`: default Wayland ON, `libgbm-dev`, asset
  manifest, dereference `assets/shaders` (`cp -aL`) with a symlink guard.
- `build-rc2.sh` / `Containerfile.wayland-labwc`: stage the complete
  patched-Sunshine assets and the host-matched NVIDIA userspace (595.112.13
  from preserved RC1), install 32-bit/ICD/ld.so.conf, and verify them in
  RUN_CHECK.  `EXPECTED_SUNSHINE_SHA=auto` for the first RC3 build.
- `docs/compatibility.md` / `docs/test-inventory.md`: RC3 assets/shaders
  symlink defect and fix; SDL 3.4.2 gyro harness investigation (12/12 on
  both versions; harness-only, not a product/SDL regression); ctest
  effective 82/82 with prerequisites.

- `make_dist.sh`: exclude the gitignored build-only wayland-candidate staging
  (Sunshine assets/NVIDIA/binary) from release tarballs (RC3 clean dist is
  1.2MB / 189 entries, matching final3; the earlier 245MB tarballs included
  build-only files).
- `Containerfile.wayland-labwc`: run the NVIDIA userspace/ICD/ld.so.conf/i386
  install block as root (was USER 1000 -> EPERM), then return to 1000.

- entrypoint-wayland-native.sh: restart 時の stale Wayland/X11 socket/
  lock/dbus-1 を起動時にクリーン (32d5402)。`podman restart` の
  pasta ポート再bind 競合は stop/start (wait 8s) で回避する検証手順に
  変更。RC3 検証 v2: 12 PASS / 0 FAIL / 2 SKIP (SHM 文字列非ログ、
  NVENC rootless 環境ブロック)。
- RC3 ソーク: 最終イメージ 37d40ba58abf で 19:59:28Z 開始 (6h、
  ソフトウェアエンコード: NVENC は rootless podman の device injection
  で CUDA_ERROR_NO_DEVICE。イメージは libs/devices/RUN_CHECK PASS)。
  ハードウェアエンコード/実ストリームはホスト fix 後に再試験。

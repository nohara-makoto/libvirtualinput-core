# P13a 提出用ドラフト（日本語） — review 8297956028

`LizardByte/libvirtualhid` 向けの短い提出用ドラフト（P13a）。この単位では
外部上流投稿なし。CLA は本人の署名のみ、エージェントは署名しない。AI 利用は
正確に開示する。

## 提案

Switch の振動をアクチュエータ別に復号する API と legacy 変換を libvirtualhid に
追加する。既存 GamepadOutput ABI と既定挙動は維持する。

- ファイル: `src/core/report.cpp`,
  `src/include/libvirtualhid/report.hpp`。
- API: `decode_switch_rumble_components`（左/右の低・高）と
  `legacy_convert`（既存 2 モータ経路）。
- 既定 ABI/挙動は変更せず、opt-in API のみ。

## base / 状態

- 旧固定 base: `53e1a949fc0784af716b782ddfa6c647cafd1f05`。
- 現行 default HEAD: `1c82d77124cdb304c693557c1f3d56455ccd203f`。
- 旧 pin の focused 証拠: ctest 166/166（original/patched）、ABI 一致、新 API
  試験 ok、既存 API 比較 ok、ASan/UBSan 清。
- 現行 HEAD への適用: パッチは `1c82d771...` にきれいに適用できる（対象は
  2 ファイルのみ）。`tests/upstream/p13a/run_extended.sh`（PATCH_FILE は
  `libvirtualhid-p13a-extended.patch`、4 ファイル gate）が固定 runner を
  この SHA に適応したもの。
- 現行 HEAD の focused 実行（上流ネイティブ回帰テスト拡張版）: original
  ctest は 199 登録 = 198 成功 + 既存 skip 1。patched ctest は 203 登録 =
  202 成功 + 既存 skip 1（失敗 0）で、per-side/left-only/right-only/stop/
  invalid/id01/legacy convert の追加 4 ケースを含む
  （量子化 40809、40000 は raw グリッドに正確な値がないため独立した直接
  コンバーター試験）。0x73 の negative ケースは有効: デコーダーは low-value
  0x40–0x72 を受け付ける（probe: 0x73/0x74/0x7F → nullopt、0x72 → 値）。
  その EXPECT_FALSE は維持し、public patch/test は試験済みソースと byte 一致。
  patched SwitchRumble フィルタ 4/4、ABI と既存 API 出力は一致、ASan/UBSan
  クリーン。ログは `tests/upstream/p13a/results/
  p13a_extended_*`、要約は `p13a_extended_summary.md`、SHA-256 は
  `tests/upstream/p13a/MANIFEST.sha256`。

## 公開文脈 / 直接 2 コマンド実証

- 管理Web修正はこの上流パッチと独立。現行公開 v3 パッケージ:
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`
  （tag `webfix-8297956028-r1`; local build manifest `9e02e026...` は OCI
  archive/index 別名）。canonical 公開 core:
  `nohara-makoto/libvirtualinput-core` main
  `d85367ebd4c431fd7e3538925c8d250c0a7b5d9a`。
- 直接の仮想デバイス実証（公開 core ビルド、2 コマンド）:
  1. `target/debug/vinputd --socket "$VINPUT_SOCKET" &`
  2. `target/debug/vinputctl demo` →
     `created device 1 at /dev/input/event1000` / `destroyed device 1`。
  これは仮想デバイスの作成/破棄の直接実証であり、P13 振動の測定では
  ない。上流の focused 試験の代替ではない。
- 既知の制約: opt-in API のみ、既定 ABI/挙動不変、広範な書き換えなし、CLA は
  本人署名のみ、AI 利用は開示、この単位では外部上流投稿なし、GPU 再試験なし。

## ライセンス / 手続き

- libvirtualhid: MIT コア + SAL 境界、試験ハーネス MPL-2.0。
- 現行 HEAD で fork/branch、最小パッチ再適用、focused 試験、既定挙動維持、
  広範な書き換えなし。CLA は本人署名のみ。
- この単位では外部上流投稿なし。

- root の plain `ls` と LD_PRELOAD（`vinputctl demo` とは別）: plain の
  `/bin/ls -ld /dev/input /dev/uinput` は ENOENT（カーネル入力デバイスなし）。
  preload 付きは
  `VINPUT_MODE=virtual LD_PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so /bin/ls -ld /dev/input /dev/uinput`
  で仮想ノードが見える。これは直接 2 コマンドの説明であり、`vinputctl demo` の
  実行ではない。

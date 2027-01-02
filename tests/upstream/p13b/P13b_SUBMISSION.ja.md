# P13b 提出用ドラフト（日本語） — review 8297956028

`SunshineStream/Sunshine` 向けの短い提出用ドラフト（P13b）。この単位では
外部上流投稿なし。CLA は本人の署名のみ、エージェントは署名しない。AI 利用は
正確に開示する。

## 提案

Sunshine に Switch Pro の evdev legacy 振動モードを opt-in で追加し、Linux
evdev FF_RUMBLE を libvirtualhid のアクチュエータ別復号経由で既存 Moonlight
低/高スロットへ重複排除前にマップする。

- ファイル: `src/config.h`, `src/config.cpp`,
  `src/platform/virtualhid_input.cpp`,
  `tests/unit/platform/test_virtualhid_input.cpp`。
- モード: `switch_rumble_mode`（`frequency_bands` 既定、`evdev_legacy`
  opt-in）、Linux 限定。既定/non-Linux/他デバイスは不変。

## base / 状態

- 旧固定 base: Sunshine `63d35f702ee9e362e43263742981836ec0710384`、
  libvirtualhid `53e1a949fc0784af716b782ddfa6c647cafd1f05`。
- 現行 default HEAD: `ae1f07048efcce70a7a5cc4d50ba274eb185f621`
  （LizardByte/Sunshine と SunshineStream/Sunshine）。
- 旧 pin の focused 証拠: SwitchRumble 6/4 → 10/10、VirtualHid 58/58。
- 現行 HEAD への適用: 適応パッチは `ae1f0704...` にきれいに適用できる
  （対象 4 ファイル、342 挿入）。P13a は `1c82d771...` にきれいに適用できる
  （2 ファイル）。`tests/upstream/p13b/apply_check_current_head.sh` がこの
  apply-check と変更ファイル集合を検証する。
- stock pin（現行 HEAD の検証）: libvirtualhid
  `499147a1a9ae5bdc5264a088e3dd7fa3f1c0d6c2`（Sunshine
  `package-lock.cmake` L70-81 の pin）。P13a と P13b の config/test hunk を
  適用し dispatch 配線だけ戻した baseline は、実際の挙動 RED となる:
  SwitchRumble 6/10 成功 / 4 統合テスト失敗、VirtualHid 54/58 成功 / 同じ
  4 失敗（コンパイル/API エラーではない）。フル P13b パッチ適用時は
  SwitchRumble 10/10、VirtualHid 58/58。旧 pin のフルビルド workflow は
  obsolete。 focused フィルタ以外の広いフルビルド主張はしない。P13b は
  未マージの P13a API に依存し、P13a なしでは単独ビルドできない。
- 旧 pin の focused 証拠は残る: SwitchRumble 6/4 → 10/10、VirtualHid 58/58。

## 統合 / 手続き

- 標準管理Web修正版/候補状態、canonical 公開 core source、実公開 OCI v3 URL
  （`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`、
  tag `webfix-8297956028-r1`; local build manifest `9e02e026...` は OCI
  archive/index 別名）と canonical 公開 core main
  `deaa3a0eec07a32747ae71f1e768218d941ae1e0` を添える。修正候補は既存公開
  パッケージの新 tag で、新しい公開パッケージではない。
- 直接の仮想デバイス実証（公開 core ビルド、2 コマンド）:
  1. `target/debug/vinputd --socket "$VINPUT_SOCKET" &`
  2. `target/debug/vinputctl demo` →
     `created device 1 at /dev/input/event1000` / `destroyed device 1`。
  これは仮想デバイスの作成/破棄の直接実証であり、P13 振動の測定では
  ない。
- 既知の制約: opt-in の `evdev_legacy` のみ、既定 `frequency_bands` と
  non-Linux/他デバイスは不変、Linux 限定、広範な書き換えなし、CLA は本人
  署名のみ、AI 利用は開示、この単位では外部上流投稿なし、GPU 再試験なし。
- 一般 gamepad 成功と P13 振動パッチの実証を区別する。
- 現行 HEAD で fork/branch、最小パッチ（P13a 含む）再適用、focused 試験、
  既定挙動維持、広範な書き換えなし。CLA は本人署名のみ。
- この単位では外部上流投稿なし。

- root の plain `ls` と LD_PRELOAD（`vinputctl demo` とは別）: plain の
  `/bin/ls -ld /dev/input /dev/uinput` は ENOENT（カーネル入力デバイスなし）。
  preload 付きは
  `VINPUT_MODE=virtual LD_PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so /bin/ls -ld /dev/input /dev/uinput`
  で仮想ノードが見える。これは直接 2 コマンドの説明であり、`vinputctl demo` の
  実行ではない。

# libvirtualinput

**特権のないコンテナで、仮想 Linux 入力デバイスを。**

非特権 Linux 環境向けのユーザーランド入力仮想化フレームワークです。仮想
キーボード、マウス、ゲームパッド、フォースフィードバック、モーションセンサーを、
特権的なホストアクセスなしで提供します。コンテナ化デスクトップ、クラウド
ゲーミング、リモートアクセス、アプリケーション試験、独自入力プロデューサー向けで、
特定のデスクトップ環境やストリーミングプロトコルに依存しません。

- **Core v0.1.0**: 公開 Core リリース（ブローカー、C ABI、preload/udev shim、
  CLI、amd64/i386、公開 `public-core` tarball。wayland はローカルビルド可）。
- **Xorg デスクトップ**: 参照/評価限定（製品保証なし）。
- **Wayland/Labwc デスクトップ**: RC3/プレビュー/実験。ネイティブ Moonlight
  受信は本ドキュメントでは未測定で、安定版に昇格しません。Core の wayland
  variant と OCI デスクトップイメージの成熟度は別で、AIO browser の実受入と
  混同しません。
- **Steam/ゲーミング実験層**: 実験用途のみ。Steam/Proton/Sunshine の完全互換は
  宣言しません。
- **状態**: Core v0.1.0 は公開済み（リポジトリ public、v0.1.0 Release に
  prebuilt tarball と notices）。AIO デモ OCI パッケージも公開済みで、
  空authfileの匿名pullを確認済み。現行の推奨は v3
  （tag `webfix-8297956028-r1`、public working digest
  `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`、40 layers）。
  v2（tag `webfix-8297956028`, public working manifest
  `31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`,
  40 layers）も同一パッケージにある。旧 public digest
  `d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  （38 layers、fix-web の build base）は履歴/再現入力として公開のまま残し、
  現行の推奨ではない。v3 の isolated 1-cycle も PASS（quickstart
  AV-only/focused）。local build manifest `9e02e026...` は v3 の OCI
  archive/index 別名で、公開 manifest digest ではない。新しいパッケージは
  作成していない。


- **本人受入（2027-01-02 15:10 JST）**: 公開 v3/`latest` のデモと標準
  Sunshine 管理画面を本人確認・採用（「問題なしです。これで行こう！」）。
  詳細は `docs/acceptance-8299959313.md`。対象はデモ/管理UIの流れのみで、
  未測定のゲーム/性能/個別 FF は主張しない。再build/再pushなし。

## P13a 上流PR状況（公開事実）

LizardByte/libvirtualhid の PR #270 は **OPEN かつ未マージ**です
（`per-side-switch-rumble` @ `5abdd887`、base `master` @ `1c82d771`、
4 ファイル/+201）。0x73 の negative ケースは有効と再確認して維持し、以前の
「除去した」という記述を訂正しました。P13b（Sunshine）は P13a のマージ/API
コミット待ちの別PRです。詳細は `docs/p13a-upstream-pr-status.md` を参照。
マージ主張はしません。

## ネイティブ Moonlight（任意プロファイル）

AIO の追加 publish でネイティブ Moonlight 受信を行う任意プロファイル
（ポート、loopback/個別 PIN pairing、LAN スコープ、検証状況の正直な記載）は
`docs/native-moonlight.md` にあります。既定は単一 8080 Web のままで、
ネイティブ client/物理入力なしの状態では実際の stream/keyboard/mouse/FF は
未測定です。

## デモ / canonical entry

AIO デモの canonical 公開入口は本リポジトリの `demos/` ツリーです。Core v0.1.0
製品は上記のライブラリ/daemon/preload/udev 面と prebuilt tarball のままです。

- 2 つの主系統:
  1. **AIO デモ（管理Web修正済み）**: `demos/all-in-one/` と公開パッケージの
     `latest` / `webfix-8297956028-r1`（完全 digest
     `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`）。
     tag または完全 digest を使う。旧 base `d93b4c94...` は下の履歴/再現欄。
  2. **Core**: v0.1.0 GitHub Release の tarball と `docs/quick-start.md`
     （ブローカー/C ABI/preload/udev/CLI）。OCI デモとは独立。
- 標準 AIO（推奨）: `demos/all-in-one/` — クリーンな all-in-one ソース/レシピと
  管理Web修正レシピ（`fix-web/`）。一行起動/ビルド/試験状況は
  `demos/all-in-one/README.md` を参照。現行の推奨は v3
  `webfix-8297956028-r1`（上記 latest/完全 digest）。Web 修正 v2/v3 は同一
  パッケージの新tag（`webfix-8297956028` / `webfix-8297956028-r1`）として
  公開済み。
- Core: 本リポジトリ — v0.1.0 broker/C ABI/preload/udev/CLI と tarball。
- 旧 2-container 互換: `demos/two-container/` — 別 main/MWS ソース/レシピを
  互換用に保持。README を参照。

### 履歴 / 再現入力（現行ではない）

- 元の AIO base `d93b4c94...`（38 layers、image ID `a0ac7d49...`）と旧
  2-container レシピは、再現/FROM 入力のために保持しており、現行の推奨では
  ない。fix-web のビルドは設計上旧 base を `BASE_IMAGE` に使う。旧公開
  tag/digest は不変。

## できること / できないこと

標準 Linux 入力 API（evdev / joydev / uinput / libudev）をユーザーランドで
再現し、設定したアプリケーション/セッション内にのみ仮想入力デバイスを公開します。
仮想キーボード/マウス/ゲームパッド、イベント/FF/モーション（対応プロファイル/
試験の範囲）を扱え、preload/udev shim 付きで producer/consumer を実行できます。
カーネルの HID/USB/evdev デバイス作成、デスクトップ/コンポジタの代替、完全な
セキュリティサンドボックスではありません。

`LD_PRELOAD` は完全なサンドボックスではありません。特権/悪意あるホスト、
互換性のないローダ、静的リンクプログラム、interpose を避けるコードで迂回/
無効化され得ます。OS/コンテナ分離、最小権限、明示的なスコープ、
`--real-input=deny` などを併用してください。

Core は Sunshine、Moonlight、Labwc、特定の GPU、特定デスクトップに依存しません。
これらはアプリケーション/統合層で、Wayland/Labwc デスクトップと Steam/ゲーミング
層は別の成熟度（プレビュー/実験）です。

**直接 LD_PRELOAD のスコープと実測結果。** Web-fix レシピは preload/
LD_PRELOAD をアプリケーション/セッション内（ラッパーまたは明示的な
`VINPUT_MODE=virtual LD_PRELOAD=...`）にのみ適用し、`/etc/ld.so.preload` による
システム全体の適用はしません。標準クイックスタートは LD_PRELOAD 不要で、
preload なし/ありの両コマンドを記載しています。CPU フルスタック（固定イメージ、
使い捨てボリューム）は 29/0 緑。GPU フォーカス標準 editable/1 ポートは
SUCCESS で AV PASS（NVENC create/`fallback=no`/`h264_nvenc` ログ、レンダラ
列挙のみで GL 描画実測なし）。Woof 終了/プロンプトは UNC（プロンプト未確立、
送信なし）で PASS として残しません。これらの AIO 実測は P13 上流 FF 作業とは
別であり、P13 の主張ではありません。

## 実装済み / 実験 / 計画

**実装済み (Core v0.1.0)**

- 非特権の永続仮想キーボード/マウス/ゲームパッド、対応プロファイル/試験での
  FF/モーション/IMU。
- evdev/uinput/udev/libudev 互換 shim、SDL2/SDL3 試験経路。
- 安定 C ABI v1、amd64/i386 クライアント、musl static の `vinputd`/`vinputctl`、
  公開 `public-core` tarball（wayland はローカルビルド可）。
- 永続論理デバイス、アプリケーション/セッションの明示スコープ、実入力拒否、
  永続デバイスの複数 producer リース。
- 任意の `vinput-wayland` ブリッジ（永続 evdev → virtual-keyboard/
  wlr-virtual-pointer、既定 OFF、wayland variant に同梱）。
- 非特権 OCI/例、systemd/Kubernetes 例。

**実験 / プレビュー**

- Wayland/Labwc デスクトップ RC3（プレビュー/実験、ネイティブ Moonlight
  受信は未測定、安定版に昇格しません）。
- パッチ版 Sunshine/Switch Pro 振動オプション（P13a/P13b）、P13c 試験専用プローブ、
  P14 DualSense/DualShock4 プロファイル（LED 未検証）、hidraw/hidapi 統合、
  Steam/ゲーミング実験層。
- Xorg デスクトップ統合（参照/評価、製品宣言には最終 `p5_xorg` 再実行が必要）。

**計画 / ロードマップ**

- ext-image-copy-capture、DMA-BUF、GPU ベンダー非依存（AMD/Intel）、
  Steam/Wine/Proton の実ゲーム評価、日本語入力、Portal、複数セッション、
  Selkies 連携、Sunshine 上流 PR、C ABI 例の拡充、広範なストレス/セキュリティ試験。
  詳細は `docs/roadmap.md`。

## Alpine / libc

`vinputd`/`vinputctl` は musl static、C クライアントライブラリと preload/udev shim は
glibc 共有（amd64/i386）です。Alpine/musl では静的ブローカー/CLI は動けますが、
glibc 共有の preload/client 互換は別途確認が必要です。最小イメージでは
bash/coreutils/libc が不足する場合があります。glibc 共有ライブラリの musl 互換を
仮定しないでください。

## クイックスタート (prebuilt tarball)

[GitHub Release](https://github.com/nohara-makoto/libvirtualinput-core/releases/tag/v0.1.0)
から Core v0.1.0 amd64 tarball
(`libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz`) を取得し、
公開の SHA256 で検証してから通常ユーザーとして導入します。

```sh
tar xf libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz
cd libvirtualinput-0.1.0-linux-amd64-public-core
sha256sum -c MANIFEST.txt
./scripts/install.sh --user --link-current
```

Release を取得する際は
`libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz.sha256`,
`libvirtualinput-0.1.0-third-party-notices.tar.gz`,
`libvirtualinput-0.1.0-runtime-notices.tar.gz` も併せて取得し、
バイナリと通知一式の対応を保ってください。

ブローカー/消費者の実行:

```sh
export XDG_RUNTIME_DIR="$(mktemp -d)"; chmod 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
~/.local/libvirtualinput/current/bin/vinputd --socket "$VINPUT_SOCKET" &
~/.local/libvirtualinput/current/bin/vinputctl doctor
~/.local/libvirtualinput/current/bin/vinputctl demo
~/.local/libvirtualinput/current/bin/vinputctl run --role=consumer -- evtest /dev/input/event1000
```

永続デバイスと詳細: `docs/quick-start.md`、
`docs/distribution.md`。

## C ABI (例)

`docs/cabi-example.md` と `docs/api.md` を参照。最小:

```c
#include <virtualinput.h>
vi_context *ctx = NULL;
vi_device_id id;
vi_event ev = { .type = 1, .code = 304, .value = 1 }; /* 例 */
vi_connect(NULL, &ctx);
vi_create_profile(ctx, "xbox360-compatible-v1", &id);
vi_submit(ctx, id, &ev, 1);
vi_destroy(ctx, id);
vi_disconnect(ctx);
```

SONAME (`libvirtualinput.so.0`)、静的/i386 リンク、エラー処理は C ABI ドキュメントに
記載しています。

## ソースビルド

```bash
cargo build --locked
cmake -S . -B build -G Ninja
cmake --build build
./scripts/make_dist.sh                 # standard
VI_DIST_WAYLAND=1 ./scripts/make_dist.sh  # wayland
```

32-bit/サニタイザ/クリーンビルドは `docs/build.md`。ブローカー/CLI は musl ターゲット、
C クライアントは glibc リンクです。

## 非特権 OCI

rootless Podman/Docker、非root、`--cap-drop ALL`、no-new-privileges、可能な範囲で
read-only/tmpfs、GPU はホスト CDI/デバイス提供を使います。ホストの
`/dev/input` を渡したり privileged を既定にしないでください。Wayland/Labwc
イメージは RC3/プレビュー、Core tarball は独立です。`docs/unprivileged-oci.md`、
を参照。

## Sunshine/Moonlight

Sunshine/Moonlight はアプリケーション/プレビュー統合で、Core 依存ではありません。
通常の Sunshine Web UI PIN でペアリングし、自動 `-0` PIN stdin に依存しないでください。
独立 FFmpeg NVENC 6h30m24s 耐久は Sunshine/Moonlight の実配信テストではありません。
`docs/sunshine-light.md`、`docs/moonlight-light.md`（
13 項目、すべて MANUAL TEST REQUIRED）を参照。

## 成熟度 / A-D

| 成果物 | 公開リリース状態 |
| --- | --- |
| A. Core v0.1.0 | **GO**（製品/tarball）、公開 Core リリース |
| B. Xorg Desktop Reference | 条件付き GO（参照/評価限定）。製品宣言には最終 `p5_xorg` 再実行 |
| C. Wayland/Labwc Desktop RC3 | RC3/プレビュー/実験として条件付き GO。ネイティブ Moonlight 受信は未測定、安定版ではない |
| D. Steam/ゲーミング実験 | 実験用途のみの条件付き GO。正式互換の宣言なし、P13c L4/Moonlight 実通信 BLOCKED、P14 LED 未検証 |

Core v0.1.0 は公開済み。B/C/D は条件付き/プレビューのままで、公開を遅らせません。
AIO デモ OCI は公開済み/匿名pull確認済み。現行推奨は v3
（public working digest `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`,
  40 layers）、v2 は public working manifest `31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`
  （40 layers）。旧 d93b4c94...（38 layers、build base）は履歴/再現入力。
  local build manifest 9e02e026 は v3 の OCI archive/index 別名。
  新しいパッケージはありません。

## 既知の制限

- カーネル HID/USB/evdev 生成なし。preload/shim スコープのみ。
- 完全なセキュリティサンドボックスではありません（`SECURITY.md`）。
- Wayland/完全 udev/logind/システム全体のデスクトップ統合や LXC/Docker イメージ
  配布は Core v0.1.0 の保証外。OCI デスクトップはプレビュー。
- SDL2/SDL3 列挙は実 `/dev/input` または完全な udev shim が必要な場合あり。
- 実 GPU/Steam/Proton/ゲームパッド+FF の同時実行やゲーム固有動作は未検証/実験。
- 広範なストレス/異常系、TSan/loom/ファジング/C ABI 網羅、正式セキュリティ監査、
  広範なハード/ゲーム検証は保証範囲外。
- 詳細は `docs/known-limitations.md`、`docs/public-compatibility-summary.md`。

## ライセンス / 表示

- Core: **MPL-2.0**（`LICENSE`）。貢献は原則 MPL-2.0。
- 第三者/帰属: `THIRD-PARTY-NOTICES.md`、ライセンス全文は `licenses/`。Core tarball は OCI
  イメージの第三者ランタイム（Sunshine、libvirtualhid Windows ドライバ、
  labwc-menu-generator、Freedoom/Woof、NVIDIA、ベース OS）を同梱しません。
  OCI イメージをビルド/再配布する場合は上流ライセンスと必要なソース/表示を
  確認してください。
- Selkies Input Interposer: MPL-2.0 上流。参照/extract 専用のベースライン試験
  （`compat/selkies/extract.sh`）で、Core にコピー/同梱しません。
  詳細は `THIRD-PARTY-NOTICES.md`。

## ドキュメント / 貢献 / セキュリティ

- `README.md`（英語）、`README.ja.md`（日本語）
- `docs/quick-start.md`、`docs/supported-environments.md`
- `docs/build.md`、`docs/distribution.md`、`docs/api.md`
- `docs/cabi-example.md`、`docs/unprivileged-oci.md`
- `docs/sunshine-light.md`、`docs/moonlight-light.md`
- `docs/known-limitations.md`、`docs/public-compatibility-summary.md`
- `docs/roadmap.md`、`docs/branch-strategy.md`
- `THIRD-PARTY-NOTICES.md`、`SECURITY.md`
- `CHANGELOG.md`

脆弱性は非公開で報告してください。秘密情報/ペアリング/ユーザーデータ/内部ホスト
情報を公開 Issue に含めないでください。公開例はプレースホルダ/一般値を使用します。

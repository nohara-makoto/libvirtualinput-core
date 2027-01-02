# All-in-One (AIO) デモ — 単一 OCI イメージ、非 root、`/data` 永続化

このリポジトリは、デスクトップ/Sunshine スタックと MWS Web アプリを 1 つの
コンテナで起動し、単一の永続 `/data` マウントを使う、依頼された単一イメージ
デモのクリーンなソースとビルドレシピです。既存の公開 2 コンテナ
イメージ/ソース/タグ/ランタイムはそのまま保持し、置き換えません。

検証済み固定成果物:
`localhost/libvirtualinput-aio:fixed-8293814597`
(ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`、
マニフェストダイジェスト `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`、
38 層、実行時 462 インストール / 467 dpkg レコード、main 432 / MWS 78 /
任意 30、sudo `1.9.16p2-3+deb13u9`、User `1000:1000`、entrypoint
`/usr/local/bin/aio-entrypoint.sh`、公開 `8080/tcp`)。

クイックスタートで使うイメージ参照（現行推奨 v3）:
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo:webfix-8297956028-r1`
（public working digest `sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`、
40 層）。完全 digest を明示する場合は
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`。
旧 fixed base
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
（amd64/linux、38 層）は履歴/再現入力（fix-web の build base）として残し、
現行の推奨ではない。local build manifest `sha256:9e02e0262471dd4544c894190a669a4efa3a71295ee7f74c3513b5147d19cf0c`
は v3 の OCI archive/index 別名で、公開 manifest digest ではない。旧
local fixed image の manifest digest
`sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`
はレジストリの transport/manifest encoding によりレジストリ digest と
異なります。公開手順で匿名 pull 結果を
記録し、最終 doc commit でこの README を同期します。

## 検証結果（現在の固定イメージ）

- 固定イメージ + 使い捨てボリュームの CPU フルスタック 29/0: メニュー起動、
  SCP/SFTP、`/data` インポート、wrong-root/default-no-SSH、永続化、クリーン
  アップが PASS。ペア、永続化、任意 SSH も受理。
- GPU フォーカス標準 editable/1 ポート（MWS 18093、新 GPU ボリューム、既存
  GPU/CPU ボリュームは保持）: クイックスタート AV PASS —
  `quickstart_rc=0`、`av_ok=true`、`audio_delivered=true`、904 フレーム /
  60.02 fps、`pair_rc=0`、NVENC H.264 create ログ、probe exec OK、正常停止。
  AIO 内部の PipeWire/WirePlumber/pipewire-pulse と vinput null sink が
  `/tmp/aio-runtime` で動作。ホストソケットマウント、手動 chmod/chown、UID
  変更は未使用。保存ログに `stack READY mode=gpu encoder=nvenc final=gpu
  fallback=no`、`NVENC_H264_CREATE_LOGGED=1`、`Found H.264 encoder:
  h264_nvenc [nvenc]` があり、マルチ参照/フォールバック警告は encoder-probe
  の警告で、実際の AV は PASS。
- レンダラ列挙: Vulkan GPU0 NVIDIA GeForce GTX 1650 (driver 595.112.13) と
  llvmpipe GPU1、EGL/OpenGL NVIDIA GTX 1650（素の GL display exec は
  DISPLAY/WAYLAND がなく、診断環境の注意）。GL 描画の実測は**主張しません** —
  列挙のみです。
- CDI 隔離: 7 ノードの hookless ローカル spec、専用 HOME/XDG、デフォルト
  bridge/read-only/tmpfs/shm-size なし、rootless cap-drop ALL/NNP/crun/
  keep-groups/user 1000。実ホスト CDI spec は未変更、hook 追加なし、ホスト
  変更なし。
- 別イメージ/別ビルドでの以前の所有者手動試験: CPU 実 AV と
  gamepad/mouse/keyboard のすべて OK（3 つの物理操作の PASS）が記録され、
  FF/gyro/全ゲーム/正常停止は所有者による言及がありません。これは別
  バージョンであり、現在の固定イメージの主張には使用しません。

## クイックスタート（標準 editable/初回、rootless、ループバック、demo/demo）

新しい名前付きボリュームでの 1 OCI コマンド、CPU 既定:

```sh
podman run --rm --name lvi-demo -p 127.0.0.1:18080:8080 -v libvirtualinput-data:/data ghcr.io/nohara-makoto/libvirtualinput-aio-demo:webfix-8297956028-r1
```

`http://127.0.0.1:18080/` を開き `demo`/`demo` でログインし、初回セットアップ
を完了します。新鮮なボリュームでは entrypoint がデモ管理者を一度設定し、
通常の PIN ペアを実行します。手動 PIN や証明書置換なしでペア済みホスト/
アプリが使えます。デスクトップは既定で 720p60。停止は
`podman stop lvi-demo`（前面なら Ctrl+C）。名前付きボリュームは残ります。
新規デモには、古いボリュームをバックアップ/確認したうえで新しい名前を
使ってください。別のホストポートは
`-p 127.0.0.1:18082:8080` のようにマップし、その URL を使います。内部
ポートは 8080/47990 のままです。明示的に CPU にする場合は
`-e LVI_ACCELERATION=cpu -e LVI_ENCODER=libx264` を追加します（既定が
CPU/libx264）。

厳格プロファイル（同一イメージ、no-new-privileges で sudo エスカレーション
禁止）:

```sh
podman run --rm --name lvi-demo-strict --cap-drop=ALL --security-opt no-new-privileges --read-only --tmpfs /tmp --tmpfs /dev/shm --user 1000:1000 -p 127.0.0.1:18080:8080 -v libvirtualinput-data:/data ghcr.io/nohara-makoto/libvirtualinput-aio-demo:webfix-8297956028-r1
```

`/tmp` と `/dev/shm` は書き込み可能な tmpfs 例外、rootfs は read-only、
`/data` は永続、sudo エスカレーションは NNP で禁止。標準プロファイルが
既定/初回: rootless/userns、書き込み可能 rootfs（再作成で消える）、
`/data` 永続、8080 単一、vinput 専用 sudo（内部管理/パッケージ導入用）。
rootless/userns が必須。rootful の UID0=host UID0 や
no-new-privileges/Restricted は同じ保証を与えません。標準の使い捨てデモを
公開サービス/本番に使わないでください。

GPU 例（rootless 専用、実 CDI 前提。実環境ではローカル 7 ノード CDI を
使用。標準環境すべてで保証するものではありません）:

```sh
podman run --rm --name lvi-demo-gpu \
  --runtime /usr/bin/crun --group-add keep-groups \
  --device nvidia.com/gpu=0 \
  -e LVI_ACCELERATION=gpu -e LVI_ENCODER=nvenc \
  -p 127.0.0.1:18080:8080 -v libvirtualinput-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo:webfix-8297956028-r1
```

GPU レンダラは列挙のみで、GL 描画の実測は主張しません。GPU プロファイルは
CPU 既定とは別で、標準クイックスタートから暗黙に推奨しません。

任意 SSH（demo-shell、明示オプトイン、既定 OFF。Web UI も必要ならブラウザ
ポートを併記）:

```sh
podman run --rm -d --name lvi-demo-ssh --network bridge \
  -p 127.0.0.1:18080:8080 -p 127.0.0.1:2222:2222 \
  -e AIO_SSH_MODE=demo-shell -e AIO_SSH_DEMO_PASSWORD=demo \
  -v libvirtualinput-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo:webfix-8297956028-r1
```

コンテナ内 0.0.0.0:2222 で OpenSSH を起動し、ホストのループバック 2222
（Web UI 用にも 18080）のみ公開。`vinput` (UID 1000、内部 sudo) で
shell/TTY と SFTP ログイン、root ログイン無効、明示的に渡したのでデモ用
パスワードのみ設定。インスタンスごとの ed25519 ホスト鍵は
`/data/etc/ssh` で生成/永続。通常スタックでは no-stack 用の変数を付けないで
ください。コンテナ内のみなら `AIO_SSH_BIND=127.0.0.1`。厳格プロファイルは
SSH を起動しません（sudo/NNP と `/run` read-only）。別個の公開鍵専用
`aio-sftp` ランチャーは任意で、明示的なインストール/起動が必要です。
`docs/SFTP-IMPORT.md` を参照。デモパスワードや SSH を公開インターネットに
露出しないでください。

## カーネル入力デバイスなしで仮想入力デバイスを見る（preload あり/なし）

preload なしの通常の `ls`:

```sh
/bin/ls -ld /dev/input /dev/uinput
```

```text
ls: cannot access '/dev/input': No such file or directory
ls: cannot access '/dev/uinput': No such file or directory
```

仮想入力ライブラリを明示的に読み込む（ラッパーなし）:

```sh
VINPUT_MODE=virtual LD_PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so /bin/ls -ld /dev/input /dev/uinput
```

```text
drwxr-xr-x? 2 root root       0 Jan  1 1970 /dev/input
crw-------? 1 root root 13, 998 Jan  1 1970 /dev/uinput
```

カーネルのパスは変わっていません。shim はこのプロセス用にディレクトリ/
キャラクタデバイスのメタデータを合成するだけで、ホスト入力デバイスは
通しません。実際のデバイス一覧やアプリには、標準ソケットを使って通常の
`vinput` ユーザーでコンシューマランチャを使います:

```sh
VINPUT_SOCKET=/tmp/aio-runtime/control.sock /usr/local/bin/aio-consumer-run /bin/ls -1 /dev/input
```

コンテナ root シェルからは同じ UID 形式で:

```sh
sudo -u vinput env VINPUT_SOCKET=/tmp/aio-runtime/control.sock /usr/local/bin/aio-consumer-run /bin/ls -1 /dev/input
```

ラッパーは `vinputctl run --role=consumer --real-input=deny` を実行し、
ブローカーソケットを使います。デバイス一覧は登録デバイスに依存します。
ピア UID チェックを無効にしたり、ホスト入力デバイスを通したりしないで
ください。これはプロセススコープの入力仮想化であり、完全なセキュリティ
サンドボックスではありません。直接の単一ライブラリ実演は 32bit ELF
警告を避けます。

## `/data` インポートと FUSE なし AppImage 起動

`/data/apps` は 1000:1000 所有で `vinput` が書き込めます。任意 SSH ゲスト
`aio-sftp` (1001:1000、sudo なし) は `/data/apps` に書けません。公開鍵
SFTP アップロードには専用 `/data/incoming`（実行時作成
`aio-sftp:vinput 2770`）を使い、その後 `vinput` が `/data/apps` にコピー/
編集して実行できます。SSH なしではホストコピー + 所有権修正が有効です。
`podman cp` は root 所有ファイルを作り得るので、標準サンドボックスでは
`podman exec -u 0 <container> chown 1000:1000 /data/apps/...`、ホスト側では
`podman unshare chown 1000:1000` を使います。`/dev/fuse` や追加権限なしで
Type2 AppImage を起動:

```sh
/usr/local/bin/aio-consumer-run /data/apps/my.AppImage --appimage-extract-and-run
# 必要な場合:
APPIMAGE_EXTRACT_AND_RUN=1 /usr/local/bin/aio-consumer-run \
  /data/apps/my.AppImage --appimage-extract-and-run
```

アプリごとの互換性/レンダラは未検証。ユーザー提供アプリは同梱せず、一般
アプリ/BIOS/ROM/Steam 内容の取得/同梱はありません。Freedoom/GL/Vulkan/
Gamepad Test は同梱のまま。インポート手順と権限は
`docs/SFTP-IMPORT.md` を参照。

## SSH/SFTP /data import（任意）と localhost-only digest

SSH/SFTP は任意で既定 OFF です。組込みの demo-shell と、別個の公開鍵専用
`aio-sftp` ゲストは `docs/SFTP-IMPORT.md` を参照してください。
`/data/apps`（1000:1000、`vinput` 書き込み可）がインポート/実行パスで、
`aio-sftp` ゲスト（1001:1000、sudo なし）はここに書けず、代わりに
`/data/incoming` へアップロードし、その後 `vinput` が `/data/apps` へ
コピー/編集します。localhost-only 試験では公開 v3/latest digest
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`
（tag `webfix-8297956028-r1`）を使い、localhost tag を使う場合は同じ digest
に解決されることを確認してください。Type2 AppImage は streamed desktop
terminal（デスクトップセッション内の端末）から
`/usr/local/bin/aio-consumer-run ... --appimage-extract-and-run` で起動し、
デスクトップ統合が必要な場合に非グラフィカルな SSH/ホスト shell から
起動しないでください。

## ビルド/ソース/レシピ（rootless、通常ユーザー）

```sh
podman build -f Containerfile.aio -t localhost/libvirtualinput-aio:dev .
```

ビルドは 2 つの公開不変ベースイメージダイジェストをマルチステージ入力に
使い、MWS の `web-server` + `static` のみコピーします。MWS サーバ状態/
認証情報/鍵/CA/ボリューム/ログはコピーしません。既定は CPU/libx264、GPU は
別オプションプロファイルで既定ではなく、このレシピはホストデバイス/
特権アクセスを追加しません。固定受入イメージはこのレシピの固定入力から
ビルドされます。その固定イメージの config/diffID を変えるためにラベル
変更/再ビルドをしないでください。`Containerfile.aio` の公開配布ソース
ラベルはこの公開リポジトリを指し、固定受入イメージは元のソースラベル/
config を provenance として保持します。公開ビルドではラベル/ソース対応を
更新して文書化します。固定イメージは受入成果物のままです。

ソース provenance: `docs/SOURCE-PROVENANCE.md` に、固定イメージ生成
commit `06656537117d63ae9dc202836cb1bd80c9b71d40`、26 つの local COPY
ファイル、その commit に戻した 3 ファイル、26 すべてが固定イメージの
SHA-256 と一致する確認を記録。ビルド上で意図的に異なるのは
`org.opencontainers.image.source` の公開リポジトリ値のみで、runtime COPY
本体は同一です。ビルド当時の内容が異なる場合は実イメージのハッシュが
正本で、対応sourceをここに記録します。

固定イメージは実行時 462 / dpkg 467、main 432 / MWS 78 / 任意 30、
`org.libvirtualinput.aio_packages=462` で、
`scripts/aio-package-check.py --expect-count 462` が PASS。30 行の差分
（既存 16 + OpenSSH 14 クロージャ）は
`docs/aio-package-delta.txt`。ソース/スナップショット詳細は
`NOTICE.md`, `docs/B4-AUDIT.md`, `docs/B4-SOURCE-LEDGER.txt`,
`docs/B4-SOURCE-SUMMARY.md` にあります。

## 静的チェック/モック（デモ起動なし）

```sh
scripts/aio-preflight.sh ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790
tests/mocks/run_aio_mocks.sh ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790
sh tests/aio_manifest_check_test.sh
python3 scripts/aio-manifest-check.py --root .
```

preflight はイメージ設定（非 root、entrypoint、8080、ラベル）、スクリプト
構文/ヘルパー、新鮮な `/data` スケルトン（所有権/書き込み、シンボリック
リンク、証明書/鍵/DB なし）、コピー済みパスにサーバ状態/鍵/ログがないこと、
MWS `ldd` 解決、main パッケージ数、復元アプリ/メニュー、ジェネレータ不在
時のメニューフォールバック、静的アプリ/メニュー、パッチ済み
stack/session/entrypoint 契約、実際の証明書 generate-only/SAN/CA:FALSE/
key-match/0600/上書きなし を確認します。モックは 12 ライフサイクルケース
(54 検証): 新規証明書-before-stack/setup-pair 1 回、既存保存/リセット
なし、マーカーなし既存のバックフィル、部分失敗でワイプなし、古い READY
拒否、不正権限、グループ孫を含む TERM、stack/MWS 終了で終了、MWS 開始
なしの上限起動タイムアウト、明示 GPU fail-fast、モード/エンコーダ不一致
拒否。すべてスタブコマンド/プロセスで、実デモスタックは使いません。

## データ契約（要約; `DATA-CONTRACT.md` 参照）

- `/data/home` が実ホーム（`/home/vinput` シンボリックリンク）。Steam/
  Steam ライブラリ、設定、セーブ、任意アプリは `/data`
  （`/data/apps`、任意 `/data/steam`）にあります。
- `/data/sunshine` は Sunshine 状態/証明書/鍵/ペアリング、`/data/mws` は
  MWS DB/設定（`/moonlight-web/server` シンボリックリンク）。これらは
  ランタイムデータで、read-only rootfs から生成されません。
- `/tmp` と `/tmp/aio-runtime` はエフェメラル。READY マーカーも
  エフェメラルで、永続状態は `/data` にあります。
- 新鮮ボリューム: 証明書を一度生成、デモ管理者 `demo/demo` を一度設定、
  通常の PIN ペア/アプリを検証。既存ボリューム: 認証/ペアを保持し、
  無条件リセット/毎回再ペア/全削除/認証緩和/TLS 検証無効をしない。
  部分初期化ボリュームはローカル修正メッセージで失敗し、ワイプしません。
- 標準 editable/サンドボックスが既定/初回（rootless/userns、書き込み可能
  rootfs、`/data` 永続、vinput 専用 sudo、8080 単一、SSH 任意明示）。
  厳格プロファイルは `--cap-drop=ALL
  --security-opt no-new-privileges --read-only --user 1000:1000` と明示
  `--tmpfs /tmp --tmpfs /dev/shm` を追加し、NNP で sudo 禁止。rootless/
  userns 必須。SSH は既定 OFF。demo-shell は標準 `vinput` (UID 1000、
  内部 sudo)、shell/TTY + SFTP、root ログイン無効、明示時のみの使い捨て
  デモパスワード、`/data/etc/ssh` のホスト鍵永続。厳格は SSH なし。
  別個の公開鍵専用 `aio-sftp` は任意。ユーザー提供アプリは同梱せず、
  `/data/apps` のインポート/編集/起動は `aio-consumer-run
  ... --appimage-extract-and-run`（Type2、`/dev/fuse`/追加 CAP なし）で、
  ホストコピー所有権を `vinput` に修正し、既存 `/data` 認証を上書きしません。
  GPU CDI は別オプションプロファイル。CDI/ランタイムパスや tmpfs/shm が
  書き込み可能例外でもホストマウント/特権ではなく、フル GPU レンダリングは
  主張しません。
- entrypoint は既存データを再帰的に chmod/chown しません。バインドマウント
  の所有権問題は診断します。OS パッケージ導入はイメージレイヤーのみで、
  ランタイム永続化ではありません。
- 永続レイアウト: 新しい名前付きボリュームはイメージの空
  `/data/{home,sunshine,mws,apps,steam}` スケルトン（1000:1000）の標準
  コピーアップ。外部の空 bind/PVC は、最初に 5 ディレクトリ（と任意 SFTP
  の `/data/incoming`）を作成し、マップされた host UID/GID がコンテナ
  1000:1000 に写像され `/data` と 5 ディレクトリに write+traverse がある
  ことを確認し、entrypoint の `check_data` が既存データを再帰 chown せずに
  欠落/誤所有で exit 2 するようにします。名前付きボリュームのコピーアップが
  標準の簡単な経路。任意 SSH 時は `/data/etc/ssh` にホスト鍵と（公開鍵
  ランチャーの）authorized_keys が入り、root 所有（または SSH ユーザー所有の
  authorized_keys）で、再帰 chown しません。

## ライセンス/ソース/NOTICE

- AIO entrypoint/launcher/スクリプト/テスト: MPL-2.0。Sunshine: GPL-3.0。
  libvirtualhid: MIT コア + SAL 境界。Debian パッケージ: イメージ内の
  `/usr/share/doc/<pkg>/copyright` と `/usr/share/common-licenses/` の
  それぞれのライセンス。主要コンポーネントの全文は `licenses/`
  (MPL-2.0, GPL-3.0, MIT, libvirtualhid ライセンス/SAL マッピング)。
- `NOTICE.md`, `docs/FILE-LICENSES.md`, `docs/B4-AUDIT.md`,
  `docs/B4-SOURCE-LEDGER.txt`, `docs/B4-SOURCE-SUMMARY.md`,
  `docs/aio-package-delta.txt` がソース/ライセンス/パッケージ対応を記録。
- 公開正規 source: Core —
  https://github.com/nohara-makoto/libvirtualinput-core 、この AIO クリーン
  source — https://github.com/nohara-makoto/libvirtualinput-aio-demo 。
  NOTICE.md と docs/FILE-LICENSES.md がライセンス/ソース対応を記録。
- ソース提供: 固定 Debian スナップショット `20261231T000000Z`
  (trixie/updates/security)、署名済み `.dsc`、記録済み URI/SHA-256 と
  `apt-get source`。Debian アーカイブキーリングで `.dsc` 署名/チェックサムを
  検証し、別のミラー/スナップショットに置き換えないでください。AIO ツリーは
  古い全ソース/ログアーカイブ、鍵、証明書、認証情報、元コンテナボリュームを
  持ちません。
- このリポジトリは upstream/fork push、タグ/メインライン操作、実 upstream
  PR 投稿を行いません。

## 主張しないこと/制限

- 現在の固定イメージの物理 gamepad/FF/gyro は未測定。3 つの物理入力の
  以前の手動試験は別バージョン。
- GL/Vulkan の**レンダリング**実測は主張せず、デバイス/レンダラ列挙と
  実 NVENC/AV ストリームのみ記録。CPU ソフトウェアレンダリングを GPU
  サポートとして提示しません。
- フル GPU コンポジタ/レンダリング、一般アプリ/BIOS/ROM/Steam 内容、公開
  本番/サービスは主張しません。公開/upstream 投稿もありません。
- 公開手順で可視化を有効にし、匿名 pull 結果を記録して、最終 doc commit で
  この README を同期します。既存 public2/core と古いタグ/ボリュームは保持します。
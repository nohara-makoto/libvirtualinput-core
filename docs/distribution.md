# 配布とバージョン管理 (P6 B5)

libvirtualinput v0.1.0 の配布方法と版管理を統一する。

## 単一バージョン

- 版の正本は `CMakeLists.txt` の `project(libvirtualinput VERSION 0.1.0 ...)`。
- Rust ワークスペース (`crates/vinputd`, `crates/vinputctl`) は `Cargo.toml` の `version = "0.1.0"`。
- C 共有ライブラリの ABI 版は `SOVERSION = PROJECT_VERSION_MAJOR` (= 0)。
  → `libvirtualinput.so.0.1.0` / `.so.0` / `.so` のシンボリックリンクを生成。

## 成果物とレイアウト

`scripts/make_dist.sh` が `dist/libvirtualinput-<VERSION>/` に集約する:

```
lib/     libvirtualinput.so.<VERSION>, .so.<MAJOR>, .so, .a,
         libvinput-preload.so, libvinput-udev.so
include/ virtualinput.h
bin/     vinputd, vinputctl   (x86_64-unknown-linux-musl, static-pie)
MANIFEST.txt  版 + 全成果物の sha256
```

- `vinputd` / `vinputctl` は musl static (PT_INTERP/DT_NEEDED なし)。
- `libvinput-preload.so` / `libvinput-udev.so` は preload 用 (版はリリースで管理、SOVERSION なし)。
- `libvirtualinput.so` / `.a` は §6 の C ABI。
- **i386 クライアント**: `lib/i386/` に 32-bit glibc 版の preload/udev/libvirtualinput を同梱
  (amd64 の `lib/` と別ディレクトリで上書きしない)。i386 プロセスは
  `VINPUT_PRELOAD=.../lib/i386/libvinput-preload.so` を明示して使用。単一 amd64 broker に
  amd64/i386 クライアントが同時接続可能。
- **配備識別子 (deploy id)**: `VERSION` ファイルは `<version>-<git-short-sha>[-dirty]`。
  同一版番号の別ビルドは別ディレクトリとして共存し、無断上書きしない。

## ビルド

```bash
# C (Release)
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build

# Rust (musl static)
cargo build --locked --release --target x86_64-unknown-linux-musl -p vinputd -p vinputctl

# 配布物一式
./scripts/make_dist.sh            # -> dist/libvirtualinput-0.1.0/
```

## 公開候補の sanitization と glibc 最小値

### glibc 最小値 (prebuilt client libs)

prebuilt の glibc 共有クライアントは Debian 13 / glibc 2.41 環境でビルド済み。
実測の最大 GLIBC シンボルバージョンは以下のとおり:

| ライブラリ | 最大 GLIBC |
| --- | --- |
| `libvirtualinput.so.0.1.0` | 2.14 |
| `libvinput-udev.so` | 2.34 |
| `libvinput-preload.so` | 2.38 |

より古い glibc では preload/udev のロードが `GLIBC_2.xx not found` で失敗し得る
（musl static の `vinputd`/`vinputctl` は独立）。配布物の `BUILD-INFO.txt` に
ビルド環境の glibc を記録する。

### 公開候補の sanitization (public-safe)

`scripts/make_dist.sh` の既定 tarball は build-verified だが、そのままでは
public-safe ではない: 内部環境の evidence/audit ドキュメント、生成物
(`__pycache__`)、開発者ホームのビルドパス、非 strip バイナリのビルドパス
を含み得る。公開用には、次のローカル sanitization を適用した public-safe 変種を
使う (既定の `make_dist.sh` ではない):

- 内部 evidence/audit ドキュメント (`doc/compatibility.md`,
  `doc/public-release-audit.md`) と gitignore 済みの `__pycache__` を除外。
- 開発者ホーム/ホスト/内部 IP/コンテナ名の参照をプレースホルダ/中立値に置換。
- `vinputd`/`vinputctl` を中立ビルドパスで再ビルドし、全 ELF を strip
  （動的 ABI シンボル/SONAME は維持）。既存の strip 済みライブラリも
  MANIFEST を再生成。
- `MANIFEST.txt` を再生成し、`BUILD-INFO.txt` に `variant=public-safe`,
  `sanitized=1`, `stripped=1`, `rebuilt_executables=1`,
  `exclusions=...` を記録。

ローカル検証: public-safe 変種で p6 `install_dist` 11/11、
`readme_quickstart` 6/6、`sha256sum -c MANIFEST.txt` OK、内部トークン/秘密
スキャン 0（中立ビルドパスと汎用コンテナユーザーの例は残るが、開発者固有の
ホスト/パス/IP/コンテナ名ではない）。この変種はローカルの準備成果物であり、
最終配布候補として所有者の公開判断を待つ状態。内部 evidence を除外するため、
公開用の compatibility summary (docs/public-compatibility-summary.md) を別途作成済み。

## インストール / アンインストール (P6 tar.gz + インストーラー)

`scripts/make_dist.sh` は `dist/libvirtualinput-<VERSION>-linux-amd64.tar.gz` を生成する。
配布物には `scripts/install.sh` / `scripts/uninstall.sh` が同梱され、非特権で導入できる:

```bash
tar xf libvirtualinput-0.1.0-linux-amd64.tar.gz
cd libvirtualinput-0.1.0-linux-amd64
sha256sum -c MANIFEST.txt
./scripts/install.sh --user                 # ~/.local/libvirtualinput/0.1.0
./scripts/install.sh --prefix /opt/vi       # /opt/vi/libvirtualinput/0.1.0
./scripts/install.sh --user --link-current  # current を明示的に切替 (既定は切替しない)
./scripts/uninstall.sh --user               # 0.1.0 ディレクトリと current のみ削除
```

- 版単位配置 (`<base>/<VERSION>/`)。`current` は `--link-current` 明示時のみ更新し、
  稼働中プロセスを無断で切替・再起動しない。
- 再インストールは既存を壊さずファイル単位で上書き。ロールバックは旧版ディレクトリを
  残すため current を戻すだけで復元可能。
- アンインストールはインストーラーが管理した VERSION ディレクトリと current のみを削除
  (無条件 `rm -rf` はしない)。
- 設定・認証情報・ユーザーデータは版管理から分離。

手動配置 (インストーラー不使用):

```bash
PREFIX=/usr/local
cmake --install build --prefix "$PREFIX"          # lib/ と include/ を設置
install -m755 dist/libvirtualinput-0.1.0-linux-amd64/bin/vinputd   "$PREFIX/bin/"
install -m755 dist/libvirtualinput-0.1.0-linux-amd64/bin/vinputctl "$PREFIX/bin/"
```

- `vinputd` / `vinputctl` は musl static なので追加の実行時依存なし。
- `cmake --install` は `build/` の configure 時の prefix に依存するため、`-DCMAKE_INSTALL_PREFIX="$PREFIX"` を付けて configure するか、上記のように `--prefix` を明示する。

## MANIFEST の検証

`make_dist.sh` が生成する `MANIFEST.txt` は「版 + 全成果物の sha256」。配布物の完全性は次で検証する:

```bash
cd dist/libvirtualinput-0.1.0
sha256sum -c MANIFEST.txt      # 全行 OK を確認
```

## 版管理の方針

- パッチ/マイナー更新時は `CMakeLists.txt` の VERSION と `Cargo.toml` の version を同時に更新する。
- C ABI の互換性を壊す変更は MAJOR を上げる (現状 0)。
- preload / udev shim は SOVERSION を持たず、リリース版で識別する。
- 正式リリースタグの作成・公開は人間の最終承認後に行う。
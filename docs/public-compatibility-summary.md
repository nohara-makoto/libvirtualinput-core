# libvirtualinput Core v0.1.0 — 公開向け compatibility summary

本文書は、内部環境情報（開発者ホームパス、ホスト名、LAN/Tailnet アドレス、コンテナ名、証拠ディレクトリなど）を除外した、公開配布向けの互換性要約です。Core tarball の `doc/` に同梱される内部 evidence は public-safe 変種から除外されており、その代替（公開向け要約）として使用できます。

## 対象とバージョン

- 製品: Core v0.1.0（`libvirtualinput`、`vinputd`、`vinputctl`、`libvinput-preload`、`libvinput-udev`）
- タグ `v0.1.0` / `release/v0.1.0-fixes`: `33b717c`
- 候補 HEAD: `541dbc4`（ブランチ `fix/rc3-blackscreen-terminal`、clean）
- Core 製品ペイロードは `33b717c` から変更なし（`include`/`crates`/`src` 差分なし）。
- C ABI バージョン 1、SONAME `libvirtualinput.so.0`、amd64/i386 クライアント、musl static ブローカー/CLI。

## 形式検証結果（候補 `541dbc4`、GPU 0、管理されたワークスペース）

| 検証 | 結果 |
| --- | --- |
| `cargo test --locked -- --test-threads=1` | 115 passed / 0 failed / 1 ignored |
| `ctest --test-dir build --output-on-failure` | 85 total / 80 passed / 0 failed / 5 skipped（前提・環境依存 SKIP、FAIL なし） |
| `build/test_abi`（ABI/SONAME/symbol） | PASS（SONAME `libvirtualinput.so.0` / `libvinput-preload.so` / `libvinput-udev.so`、動的シンボル 24） |
| `scripts/make_dist.sh`（標準 dist） | ビルド成功、MANIFEST `sha256sum -c` OK、ステージング/鍵/NVIDIA ICD JSON 断片なし |
| `tests/dist/install_dist.sh`（fresh standard tarball） | 11/11 PASS、0 fail |
| `tests/dist/readme_quickstart.sh`（fresh standard tarball） | 6/6 PASS、0 fail |
| public-safe 変種（内部 doc/pycache 除外、ビルドパス sanitize、executables 再ビルド+strip） | 220 entries、p6 11/11 + 6/6、MANIFEST OK、内部トークン/秘密スキャン 0 |

スキップされた 5 件（`p1_container`、`p4_full`、`p10_stage3f`、`p10_sdl342`、`p11_ff_upstream_compare`）は前提条件/環境依存の `SKIP_RETURN_CODE 77` であり、不合格ではありません。

## P22 / C2 対応表（公開向け要約）

P22 は「不合格」を回避しないまま、達成済み・未測定・所有者別を区別して記録します。証拠なしの PASS はありません。

| ID | 試験 | 結果 | 備考 |
| --- | --- | --- | --- |
| P22-1 | GPU MWS 復旧 | PASS | 既存 evidence による |
| P22-2 | renderer + NVENC 同一試行 | PASS | round22 実測 |
| P22-3 | menu_launch | PASS | 実測 |
| P22-4 | Doom 起動/入力/PCM + ゲーム内終了・復帰 | PASS（スクリプト証拠） | ハーネス正式判定は `--out` 契約不一致で invalid（修正済み）、クリーン再実行は新 ledger 必要 |
| P22-5 | 720p60 / 1080p60 | PASS | 実測 |
| P22-6 | Woof 終了・復帰 | PASS | CPU 正式 + GPU オリジナル P1 相互照合 |
| P22-7 | ゲームパッド 終了・復帰 | PASS（スクリプト証拠） | P22-4 と同様の正式判定注記 |
| P22-8 | 物理ゲームパッド | MANUAL | 人間の実機試験必要、未実施 |
| P22-9 | Low Res / Steam 環境 | NOT RUN / 環境不足 | 環境が不足し未試験 |
| P22-10 | ターミナル機能 + 厳密なバイト一致（explicit-key） | PASS | テキスト API パスは試験手法の課題 |
| P22-11 | NSS 存在 | 確認済み | 個別キー/証明書の復元可能性は未確認（所有者別） |
| P22-12 | セキュリティ条件 | PASS | 非特権・cap-drop 等の構成条件 |
| P22-13 | 制御停止→復旧→ログイン/ポスト/最終 | PASS | 実測（round20/22） |
| P22-14 | 中断回復 | PASS | フィクスチャ＋実中断 1 件 |
| P22-15 | LFM3/環境保全 | PASS | 保全確認済み |
| P22-16 | C2 full | PASS_FULL | round22 形式ポストトライアルゲート |
| P22-17 | P21 native（別） | 22 / 2 / 0 | C2/P22 証拠ではない |

## P22 全体判定

**NOT PASS** 維持。公開リリースに向けた残作業（所有者別含む）:

1. 固定契約（`--out` 修正済み）でのクリーンな正式再実行（新 ledger/承認が必要、GPU 再試験なしのままでは不足）
2. NSS 個別キー/証明書の復元可能性（所有者判定、秘密鍵の読取/復元なし）
3. 物理ゲームパッド MANUAL（人間の実機試験）
4. Low Res / Steam 環境（環境不足により未試験）
5. 必要に応じた NVENC プロセス別帰属（未測定）
6. バイト一致マーカー調査（所有者任意）

## 公開リリースに関する現状

- Core v0.1.0 のソース/dist 配布候補は新規privateリポジトリにstaging済み。最終配布判断は維持者の公開判断を待つ。
- 秘密鍵/認証情報/トークンは検出されていない。
- 元privateリポジトリの全履歴/アーティファクトは別管理。Core公開対象の履歴なしsource snapshotのみを新規リポジトリに収載。
- この summary は internal evidence を含まず、公衆向け tarball の `doc/` に同梱可能。

## 注意

- 本要約は公衆向け抽出版です。
- スキップ/未測定/所有者別項目を PASS とはみなしません。
- 形式検証の 5 件スキップは環境前提によるものであり、製品欠陥ではありません。
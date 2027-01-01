# VRChat Auto Optimizer

**PC をスキャンして、VRChat を「その PC で出せるいちばんきれいな画質」かつ「FPS が落ちない設定」に自動調整する、無料・オープンソースのツールです。**

[English](#english) | [設定の詳細 (docs/SETTINGS.md)](docs/SETTINGS.md)

```
[1/4] デバイスをスキャンしています...
  CPU             : AMD Ryzen 7 7800X3D 8-Core Processor  8C/16T  [ランク 4/4]
  メモリ          : 32 GB DDR5 6000 MT/s
  GPU             : NVIDIA GeForce RTX 4070 SUPER  12 GB  driver 32.0.15.xxxx  [ランク 3/4]
  ディスプレイ    : 2560x1440 @ 144Hz（最大 144Hz）
  VR              : Meta Quest 3 / SteamVR / Virtual Desktop
  プレイモード    : VR (前回の VRChat から自動判定)
  最適化ランク    : 描画 2/4 ・ アバター表示 3/4

[2/4] 最適化プラン
  分類          設定                              現在                      変更後
  [描画]        アンチエイリアス                  オフ (x1)              -> x4
  [描画]        ピクセルライト数                  高                     -> 中
  [アバター]    最大表示アバター数                80 体                  -> 40 体
  [キャッシュ]  キャッシュ容量                    未設定                 -> 80 GB
  ...
[3/4] 確認
上記の 7 件の変更を適用しますか？ [Y/N]
```

## 特長

- **ダブルクリックだけ** — スキャン → 変更内容を表示 → `Y` で適用。
- **フルスキャン** — CPU / GPU / VRAM / メモリ / モニターのリフレッシュレート / ストレージ / 電源 / VR 機器（SteamVR・Meta Quest Link・Virtual Desktop）/ VRChat の現在の設定とログを調べます。
- **ハードに合わせた最適値** — GPU と CPU をそれぞれ 0〜4 のランクに分け、
  「画質（GPU 側）」と「アバター表示（CPU 側）」を別々に最適化します。VR は両目ぶん描画するので 1 段階控えめにして FPS を守ります。
- **実際の負荷を測って合わせる** — VRChat を起動したまま実行すると、30 秒間 GPU 使用率と VRAM を実測します。
  重すぎれば画質を 1 段階下げ（上げる変更は一切しません）、余裕があれば 1 段階上げます。スペック表だけでは分からない、その PC・その遊び方に合わせます。
- **安全** — 変更前に必ずバックアップ。exe のメニュー `3`（元に戻す）でいつでも元通り。管理者権限は不要です。
- **VRChat 本体には触りません** — 変更するのは VRChat 自身が保存しているユーザー設定と、VRChat 公式ドキュメントに載っている `config.json` だけです。MOD・DLL 注入・ゲームファイルの改変は一切しません。
- **通信しません** — スキャン結果はこの PC の中だけで使われ、どこにも送信されません。
- **日本語 / English** — Windows の言語に合わせて自動で切り替わります。

## 使い方

1. [Releases](../../releases/latest) から **`VRChatAutoOptimizer.exe`** をダウンロードします（インストール不要・このファイル 1 つだけ）。
2. **おすすめ:** VRChat をいつもどおり起動し、よく行くワールドに入ります（VR ならヘッドセットをかぶったまま）。
3. **`VRChatAutoOptimizer.exe`** をダブルクリックし、メニューで `1`（最適化する）→ Enter。
4. 「負荷を測りますか？」に `Y`。30 秒間、普段どおり過ごしてください。
5. 測定が終わったら **VRChat を終了**します（VRChat は終了時に設定を上書きするため）。
6. 表示された変更内容を確認して `Y` → Enter。
7. VRChat を起動すれば反映されています。
VRChat を起動せずに実行すると、測定なし（スペックだけで判断）で最適化します。測定結果は 14 日間使われます。

exe のメニュー:

| 番号 | 内容 |
|---|---|
| `1` | スキャンして最適化（変更前に確認あり） |
| `2` | 診断だけ。設定は一切変更しません |
| `3` | バックアップから元に戻す |

> **「Windows によって PC が保護されました」と表示されたら**
> コード署名（有料）をしていないため表示されます。「詳細情報」→「実行」で起動できます。
> exe はこのリポジトリのソースから GitHub Actions 上で自動ビルドしたもので、Releases の `SHA256SUMS.txt` で改ざんがないか確かめられます。

> **exe を使わない方法**: Releases の ZIP（または Code → Download ZIP）を展開して `Start-Optimizer.bat`（最適化）/ `Scan-Only.bat`（診断だけ）/ `Restore-Settings.bat`（元に戻す）を使うこともできます。
> ZIP は展開前に右クリック →［プロパティ］→「許可する」にチェックしておくと警告が減ります。

## 何を変更するの？

GPU・CPU・VRAM・メモリから決めた **ランク（0〜4）** ごとに、次の値にそろえます。
「—」の項目はあなたの今の設定をそのまま残します。

### 画質（GPU のランクで決定）

| 設定 | ランク 4 | 3 | 2 | 1 | 0 |
|---|---|---|---|---|---|
| アンチエイリアス | x8 | x4 | x4 | x2 | x2 |
| 影の品質 | 高 | 高 | 高 | 中 | 低 |
| ピクセルライト数 | 高 | 高 | 中 | 低 | 低 |
| パーティクル物理の品質 | 高 | 高 | 中 | 中 | 低 |
| LOD（ディテール） | 高 | 高 | 高 | 高 | — |
| ミラー解像度 | フル | フル | — | — | — |
| パーティクルリミッター | オフ | オフ | オフ | オン | オン |
| F12 スクリーンショット | 4K | 4K | — | — | — |

アンチエイリアスは基本的に「オフ」にはしません（シェーダーによっては見た目が崩れるため、最低でも x2）。
ただし **VR では重くなりすぎないよう、次の上限があります**:

- VRAM が 8 GB 以下の GPU → 最大 x2
- SteamVR の解像度を手動で 120% 以上にしている → 最大 x2、かつ今の値より上げない
  （解像度を上げること自体がアンチエイリアスの役割をするため。両方を上げると最も重くなります）

### アバター表示（CPU とメモリのランクで決定）

| 設定 | ランク 4 | 3 | 2 | 1 | 0 |
|---|---|---|---|---|---|
| 最大表示アバター数 | — | 40 体 | 30 体 | 20 体 | 12 体 |
| 重いアバターのブロック | — | — | — | Very Poor | Very Poor |

フレンドの「常に表示」設定はそのまま使えます。すでにもっと厳しい設定にしている場合は、ゆるめません。

### そのほか

| 設定 | 内容 |
|---|---|
| FPS 上限（デスクトップのみ） | モニターのリフレッシュレートに合わせる（VR はヘッドセット側で決まるので変更しません） |
| キャッシュ容量 / 保持期間 | ドライブの空きに応じて 50〜120 GB / 30〜90 日。今より小さくはしません |
| バックグラウンド録画（Game Bar） | オンになっている場合だけオフに |
| VRChat が使う GPU | 内蔵 GPU と外付け GPU の両方がある PC（主にノート PC）で、VRChat を高性能 GPU に固定 |

### ランクの決め方

- **GPU**: [`src/data/gpus.json`](src/data/gpus.json) の性能スコア（RTX 4090 = 100）で判定。ノート PC 用 GPU は 0.75 倍。VRAM が少ない場合は上限あり（6 GB 以下 → 最大 2 など）。
- **CPU**: VRChat は CPU（とくにメインスレッド）の影響が大きいため、世代・グレード・X3D かどうかで判定。メモリが 16 GB 前後なら最大 2、8 GB なら最大 1。
- **VR**: どちらも 1 段階下げます。
- **実測（任意）**: GPU 使用率のピーク付近が 95% 以上、または VRAM が 92% 以上埋まっていたら画質ランクを 1 段階下げ、その場合は今より重くなる変更を一切しません。
  ピーク付近が 65% 以下で VRAM に余裕（75% 以下）があれば 1 段階上げます（GPU 本来のランクが上限）。GPU がほとんど使われていない測定（ヘッドセット休止中など）や、プレイモード・GPU が違う測定は使いません。
- プレイモードは前回の VRChat のログから自動判定します（VR とデスクトップの両方で遊ぶ人は `-Mode VR` がおすすめ）。

## しないこと

- VRChat の実行ファイル・ゲームデータの改変、MOD、DLL 注入
- 管理者権限が必要なシステム設定（HAGS・電源プラン・BIOS など）の変更 → 必要なら「おすすめ」として表示するだけです
- Windows のゲームモードの変更（VR で効果があるという確かな根拠がなく、オフにしている人はたいてい理由があるため）
- SteamVR・Virtual Desktop・Quest Link の設定の変更 → 「おすすめ」として表示するだけです
- ネットワーク通信
- 個人ファイルの読み取り（調べるのはハードウェア情報と VRChat の設定・ログの先頭部分だけです）

## 手動のおすすめ

スキャン結果に応じて、ツールでは変更しない（変更すべきでない）項目をアドバイスします。例:

- モニターが最大リフレッシュレートで動いていない（デスクトップモードのみ。VR ではヘッドセット側で決まるため）
- GPU ドライバーが古い
- メモリの XMP / EXPO が無効かもしれない
- キャッシュが HDD にある / 空き容量が少ない
- Virtual Desktop・Quest Link・SteamVR のおすすめ設定（SteamVR の解像度を手動で上げている場合はその値も表示）
- カクつく場合の HAGS オフ（[VRChat 公式のトラブルシューティング](https://help.vrchat.com/hc/en-us/articles/10292084930323-I-m-experiencing-performance-issues-heavy-frame-drops)にある対策）
- 高リフレッシュレートのモニター向けの Steam 起動オプション（`--fps=144` など。自動でクリップボードにコピーします）

## バックアップと復元

適用のたびに `%LOCALAPPDATA%\VRChatAutoOptimizer\backups\<日時>\` に保存されます。

- `manifest.json` — 変更した値の元のデータ（「元に戻す」で使います）
- `VRChat-settings-full-backup.reg` — VRChat の設定をまるごと書き出したもの（ダブルクリックでも戻せます）
- `config.json` — 変更前の config.json

スキャン結果と変更内容のレポートは `%LOCALAPPDATA%\VRChatAutoOptimizer\reports\` に保存されます。

## コマンドラインで使う

```powershell
powershell -ExecutionPolicy Bypass -File .\src\VRChatOptimizer.ps1 [オプション]
```

| オプション | 説明 |
|---|---|
| `-Mode Auto\|VR\|Desktop` | プレイモード（既定は自動判定） |
| `-ScanOnly` | 診断だけ（変更しない） |
| `-Yes` | 確認なしで適用（VRChat が起動中なら中止） |
| `-Skip Graphics,Fps,Avatars,Cache,Windows` | 指定したカテゴリは変更しない |
| `-Measure [-MeasureSeconds 30]` | VRChat 起動中なら確認なしで負荷を測定する（10〜300 秒） |
| `-Restore [-BackupId 20260101-120000]` | バックアップから復元 |
| `-Language ja\|en` | 表示言語 |

exe にも同じオプションを渡せます（例: `VRChatAutoOptimizer.exe -ScanOnly`）。オプションを付けるとメニューを出さずに実行します。

例: アバター表示とWindowsの設定は変えずに、VR 向けに最適化する

```powershell
.\VRChatAutoOptimizer.exe -Mode VR -Skip Avatars,Windows
```

## 動作環境

- Windows 10 / 11（PowerShell 5.1 は Windows に標準搭載）
- VRChat PC 版（Steam / Meta）を **一度起動したことがある** こと（設定がまだ無いと変更できません）
- Quest 単体（スタンドアロン）版は PC から設定を変えられないため対象外です

## よくある質問

**Q. 設定が元に戻っている**
ゲーム内でグラフィックの「プリセット（低/中/高）」を押すと個別設定が上書きされます。VRChat の大型アップデート後に戻ることもあります。もう一度 exe（または `Start-Optimizer.bat`）を実行してください。

**Q. 重くなった / 好みと違う**
exe のメニュー `3`（または `Restore-Settings.bat`）で元に戻せます。一部だけ変えたくない場合は `-Skip` を使ってください。
VR で重いときは、まず SteamVR の解像度（［設定］→［ビデオ］）とゲーム内のアンチエイリアスを確認してください。どちらも描画の負荷を大きく左右し、両方を上げると最も重くなります。

**Q. 自分の GPU が「未登録」と表示される**
VRAM の量から推定しています。[Issue](../../issues) で GPU 名を教えていただくか、[`src/data/gpus.json`](src/data/gpus.json) に追加する Pull Request を歓迎します。

**Q. VRChat の利用規約的に大丈夫？**
このツールはゲーム内の設定画面で変えられる値と、VRChat 公式ドキュメントで説明されている `config.json` だけを変更します。ゲームの改造はしません。

## 開発に参加する

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

- テストは実際の VRChat 設定ではなく、使い捨てのレジストリキーと一時フォルダで行います。
- 各設定値の意味と、その根拠（どう確認したか）は [docs/SETTINGS.md](docs/SETTINGS.md) にまとめています。
- GPU の追加・ランクの調整は `src/data/gpus.json` と `src/data/profiles.json` を編集するだけです。
- exe のビルド: `powershell -ExecutionPolicy Bypass -File .\build\Build-Exe.ps1 -Zip`（Windows 標準の C# コンパイラを使うので追加のインストールは不要）。`src\` の中身を埋め込んだ小さな起動用 exe で、実行時に `%LOCALAPPDATA%\VRChatAutoOptimizer\app` に展開して Windows PowerShell で動かします。`v*` タグを push すると GitHub Actions がビルドしてリリースに添付します。

## 免責事項

本ツールは VRChat Inc. とは関係のない非公式ツールです。「VRChat」は VRChat Inc. の商標です。
ご利用は自己責任でお願いします（変更内容はいつでも復元できます）。ライセンス: [MIT](LICENSE)

---

## English

**VRChat Auto Optimizer scans your PC and sets VRChat to the best-looking settings your hardware can run without losing frame rate.**

1. Download **`VRChatAutoOptimizer.exe`** from [Releases](../../releases/latest) (no install; this one file is all you need).
2. Recommended: start VRChat and go to a world you usually visit.
3. Double-click the exe, choose `1` (Optimize) and answer `Y` to measure the real GPU load for 30 seconds. Then close VRChat when asked.
4. Review the plan, press `Y`, and start VRChat again.

If SmartScreen appears, click "More info" → "Run anyway": the exe is not code-signed. It is built from this repository's source by GitHub Actions; check it against `SHA256SUMS.txt` in the release. The menu also offers scan-only (`2`) and restore (`3`), and the exe accepts the same command-line options as the script. Prefer scripts? The release ZIP contains `Start-Optimizer.bat`, `Scan-Only.bat` and `Restore-Settings.bat`.

The measurement adjusts the graphics rank for this PC: overloaded (GPU peak ≥ 95 % or VRAM ≥ 92 %) → one rank lower and nothing is raised; clear headroom (peak ≤ 65 %, VRAM ≤ 75 %) → one rank higher, never above the GPU's own rank. Without VRChat running the tool works from specs alone.

Scan-only (`2`) only diagnoses; restore (`3`) undoes everything from the automatic backup.

**How it works**: it ranks your GPU (with a VRAM cap) and your CPU (with a RAM cap) from 0 to 4, lowers both by one in VR, and sets anti-aliasing, shadows, pixel lights, particle physics, LOD, mirror resolution, the particle limiter, the desktop FPS limit, avatar culling, heavy-avatar blocking, cache size and a few per-user Windows gaming settings (see the tables above and [docs/SETTINGS.md](docs/SETTINGS.md)). In VR, anti-aliasing is capped at x2 on GPUs with 8 GB of VRAM or less, and when SteamVR's render resolution was raised by hand it is never raised above your current value. Windows Game Mode is left as you set it.

**What it never does**: modify VRChat's game files, inject anything, need admin rights, or send data anywhere. It only writes VRChat's own per-user settings (the same values the in-game menu writes) and the officially documented `config.json`. Every change is backed up first.

Requirements: Windows 10/11, VRChat for PC launched at least once. Tests: `tests\Run-Tests.ps1`.

This is an unofficial tool, not affiliated with VRChat Inc. MIT licensed.

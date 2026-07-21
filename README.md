# VITA (Realtime-HR/BP for iOS)

指先を前面カメラ近くに乗せるだけで、rPPG(remote PPG)信号から心拍数(HR)・心拍間隔(IBI)・血圧(SBP/DBP)をリアルタイムに推定するiOSアプリです。

## 概要

- 前面カメラの映像から指先のGreenチャンネル値を抽出し、脈波(PPG)信号として解析します。
- 画面上部を明るい緑色に光らせることで、指先への光源として利用します。
- 検出した拍動から、非対称サイン波モデルによる理想波形フィッティングを行い、波形の歪み(Distortion)や形態情報から血圧を推定します。
- 心拍間隔(IBI)を用いたバイオフィードバック機能(振動・MIDI音・強化学習エージェントによる刺激生成)も搭載しています。
- IMU(加速度・ジャイロ)の記録、CSVでのセッション書き出しにも対応しています。

## 免責事項

本アプリは研究・実験用途のソフトウェアです。医療機器ではなく、診断・治療目的での使用を意図していません。表示される血圧・心拍等の数値は参考値であり、医療上の判断に使用しないでください。

## 動作要件

- iOS 17.0以降
- 前面カメラ搭載のiPhone実機(Xcodeシミュレータではカメラが使えないため実機のみ)
- Xcode(最新版を推奨)
- Apple Developer アカウント(実機ビルド・署名に必要)

## セットアップ

このリポジトリの `VITA.xcodeproj` は `scripts/generate_project.rb` によってソースツリーから毎回自動生成されます。プロジェクトファイルを直接編集する運用はしていません。

1. リポジトリを取得

   ```sh
   git clone <このリポジトリのURL>
   cd VITA
   ```

2. 署名情報を設定

   ```sh
   cp .env.example .env
   ```

   `.env` を開き、`VITA_TEAM_ID` に自分のApple Developer Team ID(developer.apple.com の Membership 画面で確認できます)を設定してください。`.env` は `.gitignore` 済みで、リポジトリには含まれません。

3. 血圧推定係数ファイルを配置

   `VITA/Resources/realtime_bp_coefficients.json` はアプリ起動時に読み込まれる血圧推定モデルの係数ファイルですが、学習に使ったセッションの内部メタデータ(識別子・日時)を含むため、このリポジトリには含めていません。同じ場所に自分の係数ファイルを配置してください(フォーマットは `models` / `alpha_map` / `alpha_pp` キーを持つJSON)。

4. プロジェクトを生成

   ```sh
   ruby scripts/generate_project.rb
   ```

5. 実機にビルド・インストール

   ```sh
   xcrun xctrace list devices   # 接続中の実機のUDIDを確認
   ruby scripts/build_device.rb <device-udid>
   ```

   このスクリプトはビルド後、`scripts/verify_device_signing.rb` により署名(TeamIdentifier・署名者・対象デバイス)を自動検証します。

## ディレクトリ構成

```text
VITA/
├── App/            アプリ起動まわり(AppDelegate, SceneDelegate, Info.plist, AppIcon)
├── Camera/         前面カメラ制御・Greenチャンネル抽出・タッチ品質判定
├── Core/           PPG解析・血圧推定ロジック(SinBPDistortion等)
├── Core/bp/         血圧推定の補助モデル・特徴量処理
├── Biofeedback/    IBIに基づく振動・MIDI・強化学習エージェント
├── IO/             CSV書き出し・セッション記録・リプレイ
├── Sensors/        IMU記録
├── UI/             画面(MainViewController等)
└── Resources/      係数ファイル・MIDI素材
scripts/            プロジェクト生成・実機ビルド・署名検証スクリプト
VITATests/          ユニットテスト
```

## テスト

```sh
ruby scripts/generate_project.rb
xcodebuild -project VITA.xcodeproj -scheme VITA -destination "platform=iOS Simulator,name=iPhone 16" test
```

## ライセンス

未定。

# Smart Glasses

自作スマートグラス(XIAO ESP32S3 Sense)とMacを連携するmacOSアプリです。グラスが届くまでは、Macのカメラとマイクで使えます。

できること: 写真・動画・録音、文字起こし、文字翻訳、会話翻訳、読み上げ、物体認識、AIへの質問、GPT-Live音声会話、ライブラリと履歴の管理、接続テスト。

**どこまで動作を確認したかは [docs/verification.md](docs/verification.md) にまとめています。** グラスの実機は基板からの受信まで確認済みです。LED・ボタンと、OpenAIの各サービスは未検証です。

## 必要なもの

- macOS 26以降
- Xcode 26以降、[XcodeGen](https://github.com/yonaskolb/XcodeGen)

## ビルド

```bash
xcodegen generate
```

```bash
open SmartGlasses.xcodeproj
```

初回のビルドで、whisper.cpp公式のXCFramework(約67MB)を取得し、チェックサムを照合します。

既定はアドホック署名です。この場合、ビルドし直すたびにカメラなどの許可やキーチェーンの確認が再び出ることがあります。避けるには、`Config/Local.xcconfig`(Gitの管理外)に自分の署名を設定します。

```
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = あなたのチームID
```

## 最初の設定

| 機能 | 設定する場所 |
|---|---|
| 文字起こし | 設定 > 文字起こし で、macOSの音声認識データか Whisper のモデルを導入 |
| 翻訳 | 設定 > 翻訳・読み上げ で、言語の組み合わせの翻訳データを導入 |
| YOLO26n | 設定 > 物体認識 でライセンスを確認して導入 |
| ChatGPT / OpenAI API / ローカルAI | 設定 > AI |
| グラス | 設定 > スマートグラス で接続先を入力 |

## AI接続先

エラーや利用上限のときも、別の接続先や課金方法へ自動で切り替えることはありません。

| 接続先 | 料金 | 送信先 |
|---|---|---|
| ChatGPT | プランの利用枠またはクレジット | OpenAI |
| OpenAI API | 従量課金(ChatGPTプランとは別) | 設定した接続先 |
| ローカルAI(Ollama) | なし | 設定した接続先(既定はこのMac) |
| GPT-Live | 従量課金(API専用) | OpenAI |

ChatGPT接続は、OpenAI公式の[オープンソース・ローカル実行アプリ向けの手順](https://developers.openai.com/siwc/token-sharing-open-source)に沿っています。認証情報とAPIキーはキーチェーンに保存します。

## グラス

- 通信形式(暫定): [docs/glasses-protocol.md](docs/glasses-protocol.md)
- ファームウェア案: [firmware/SmartGlassesXIAO](firmware/SmartGlassesXIAO)。`python3 tools/setup_secrets.py` でWi-Fi情報を入力し、`secrets.h` を作ります(2.4GHzのみ)。
  - Arduino IDEのボードマネージャで「esp32 by Espressif Systems」3.xを導入します(標準構成はダウンロード約1.2GB。展開後はさらに必要)。
  - ボードは「XIAO_ESP32S3」、ツール > PSRAM は「OPI PSRAM」を選びます。初期設定の「Disabled」ではカメラが動きません。
- グラスなしでMac側の受信を試す模擬サーバー: `python3 tools/mock_glasses.py 画像.jpg`

## 構成

| フォルダー | 内容 |
|---|---|
| `SmartGlasses/App` | 起動、全体の状態と操作 |
| `SmartGlasses/Capture` | カメラ・マイク・録画・音声出力。Macとグラスの映像は `MediaHub` に集約 |
| `SmartGlasses/Glasses` | グラスとの通信 |
| `SmartGlasses/Speech` `Translation` `Detection` `AI` | 各処理 |
| `SmartGlasses/Views` | 画面 |

## テスト

単体テストはそのまま実行できます。実モデルを使う統合テストは、次の環境変数を付けたときだけ動きます(`xcodebuild test` では先頭に `TEST_RUNNER_` を付けます)。

`SG_WHISPER_MODEL` `SG_AUDIO_JA` `SG_AUDIO_EN`(「コーヒー」「coffee」を含む音声) `SG_IMAGE`(人が写った画像) `SG_YOLO_ZIP` `SG_OLLAMA_MODEL` `SG_GLASSES_PORT`(模擬サーバーの映像ポート 8181。ほかのポートは前後の番号) `SG_SPEAK`(音が鳴ります)

`SMARTGLASSES_DATA_DIR` を指定して起動すると、履歴とモデルの保存先を変更できます。

## 外部コンポーネント

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp): MIT
- [Ultralytics YOLO26n](https://www.ultralytics.com/license): AGPL-3.0。**同梱していません。** モデルを含めて配布・提供する場合は、AGPL-3.0の条件を守るか、商用ライセンスが必要です。

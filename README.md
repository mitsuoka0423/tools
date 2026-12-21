# tools

自分の Mac で使うツールを置くリポジトリです。

## 方針

- OSS への依存を避け、できるだけ Apple 標準のフレームワークだけで作る
- macOS ネイティブのアプリとして作る
- 設定はテキストファイルに書き出し、dotfiles で管理できるようにする

## ツール

ツールごとにディレクトリを分けています。

| ツール | 概要 |
| --- | --- |
| [MitsuTools](MitsuTools) | クリップボード履歴やウィンドウ配置など、日常の操作を補うメニューバーアプリ。機能はモジュールとして追加する |

## MitsuTools のインストール

Homebrew の cask で入れます。macOS 27（Golden Gate）以上が必要です。

```sh
brew tap mitsuoka0423/tools https://github.com/mitsuoka0423/tools
brew trust --cask mitsuoka0423/tools/mitsu-tools
brew install --cask mitsu-tools
```

- このリポジトリ名は `homebrew-` で始まらないので、`brew tap` に URL を渡します。
- `brew trust` は、公式以外の tap の cask を読み込むために必要です（Homebrew 7 以降）。1 回だけ実行します。

入れたあとに、次のことをします。

1. MitsuTools を開く（メニューバーにアイコンが出ます）。
2. 「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で MitsuTools をオンにする。ウィンドウの操作や、選択範囲の自動コピー、キーの置き換えなどに使います。
   - macOS 27（Golden Gate）では、この項目の名前が変わっています（英語表記では「Device Control and Data Access」）。
   - 「入力監視」の許可は使いません。一覧に出てきても、オンにする必要はありません。
3. dotfiles で設定を管理しているなら、`~/.config/mitsutools/config.toml` をリンクする（アプリを開く前でも後でもよい）。

### キーの置き換え（試験中）

Karabiner-Elements のように、キーを別のキーに置き換えます。設定の「キーの置き換え」でオンにします。

- キーの組み合わせを置き換える（例: `ctrl+h -> delete`）
- 修飾キーを単独で押して離したときに、別のキーを送る（例: `left_cmd -> eisu`、`right_cmd -> kana`）
- 前面にあると置き換えないアプリを決められる

```toml
[keyremap]
rules = ["left_cmd -> eisu", "right_cmd -> kana", "ctrl+h -> delete"]
except_apps = ["com.apple.Terminal"]
```

使う許可はアクセシビリティだけです。入力監視の許可を求めないため、Caps Lock や修飾キーどうしの入れ替えはできません。それらは「システム設定 › キーボード › キーボードショートカット › 修飾キー」で変更してください。

### 更新

アプリは自分では更新を確かめません。Homebrew で更新します。

```sh
brew update && brew upgrade --cask mitsu-tools
```

### アンインストール

```sh
brew uninstall --cask mitsu-tools
```

`--zap` を付けると、アプリが保存した設定やキャッシュも消します（`~/.config/mitsutools/config.toml` は消しません）。

### Brewfile で管理する

```ruby
tap "mitsuoka0423/tools", "https://github.com/mitsuoka0423/tools"
cask "mitsu-tools"
```

`brew trust` は Brewfile には書けないので、新しい Mac では 1 回だけ手で実行します。

配信とリリースの手順は [MitsuTools/docs/RELEASE.md](MitsuTools/docs/RELEASE.md) を参照してください。

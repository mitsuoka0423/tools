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
2. 「システム設定 › プライバシーとセキュリティ › デバイスの制御とデータへのアクセス」で MitsuTools をオンにする（アクセシビリティの許可）。ウィンドウの操作や、選択範囲の自動コピー、キーの置き換えなどに使います。
   - macOS 26 までの「アクセシビリティ」が、macOS 27 でこの名前になりました（英語では「Device Control and Data Access」）。macOS 27.3 のベータ版では、さらに別の名前（英語で「System & App Protection Override」）に変わっています。アプリの画面とこの文書では「アクセシビリティ」と呼びます。
   - 「入力監視」の許可は使いません。一覧に出てきても、オンにする必要はありません。
3. dotfiles で設定を管理しているなら、`~/.config/mitsutools/config.toml` をリンクする（アプリを開く前でも後でもよい）。

### キーの置き換え（試験中）

Karabiner-Elements のように、キーを別のキーに置き換えます。設定の「キーの置き換え（試験中）」でオンにします。

- キーの組み合わせを置き換える（例: `ctrl+h -> delete`）
- 修飾キーを単独で押して 1 秒以内に離したときに、別のキーを送る（例: `left_cmd -> eisu`、`right_cmd -> kana`）。その間にほかのキーやクリックがあれば送らない
- 前面にあると置き換えないアプリを決められる

```toml
[keyremap]
rules = ["left_cmd -> eisu", "right_cmd -> kana", "ctrl+h -> delete"]
except_apps = ["com.apple.Terminal"]
```

ルールは `元のキー -> 置き換え先` の形で書きます。同じ元のキーを 2 回書いたときは、後のほうを使います。読めないルールは無視します。使える名前は次のとおりです。

<!-- この表と実装が合っているかは MitsuTools/scripts/check-key-remap-docs.sh で確かめる -->
```text
単独で押す修飾キー  left_cmd right_cmd left_opt right_opt left_ctrl right_ctrl left_shift right_shift
組み合わせる修飾キー  ctrl opt shift cmd
文字と数字  a〜z 0〜9 - = [ ] ; ' , . / \ `
移動  left right up down home end pageup pagedown
編集  return enter tab space delete forwarddelete escape
ファンクション  f1〜f20
日本語入力  eisu kana
```

- 組み合わせは `ctrl+opt+left` のように `+` でつなぎます。`enter` はテンキーの Enter です。
- 一覧にないキーは `keycode:10` のように、キーコードで書けます。
- 使う許可はアクセシビリティだけです。
- Caps Lock と、修飾キーどうしの入れ替えは扱いません。macOS 標準の「システム設定 › キーボード › キーボードショートカット › 修飾キー」で行います。
- パスワードの入力欄では置き換えません。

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

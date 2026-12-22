# 配信リリース

MitsuTools は、Developer ID で署名して Apple の公証を受けた zip を GitHub Release で配信し、Homebrew の cask（このリポジトリの `Casks/mitsu-tools.rb`）で入れます。公証済みなので、Gatekeeper に止められずに開けます。アプリ自身には更新の仕組みを持たせていません（Sparkle はやめました）。更新は `brew upgrade` で行います。

配信は GitHub Actions（リポジトリ直下の `.github/workflows/mitsutools-release.yml`）で行います。`mitsutools-v` で始まるタグを push すると、次の順に自動で進みます。このリポジトリにはほかのツールも入るので、タグにはツール名を付けます。

1. Developer ID で署名してビルドし、Apple の公証を受ける
2. zip を作り、`Casks/mitsu-tools.rb` の `version` と `sha256` を書き換える
3. GitHub Release を作り、zip を添付する
4. 書き換えた cask を main にコミットする

証明書と鍵は GitHub Secrets から一時的に読み込み、終わったら消します。

## 入れる・更新する

このリポジトリを tap として登録します。リポジトリ名が `homebrew-` で始まらないので、URL を渡します。公式以外の tap の cask は、信頼してから読み込まれます（Homebrew 7 以降）。ここまでは、1 回だけです。

```sh
brew tap mitsuoka0423/tools https://github.com/mitsuoka0423/tools
brew trust --cask mitsuoka0423/tools/mitsu-tools
brew install --cask mitsu-tools
```

更新は、これだけです。アプリは自分では更新を確かめません。

```sh
brew update && brew upgrade --cask mitsu-tools
```

入れたあとに、次のことをします。

1. 「システム設定 › プライバシーとセキュリティ › デバイスの制御とデータへのアクセス」で MitsuTools をオンにする（macOS 26 までの「アクセシビリティ」）。
2. dotfiles で設定を管理しているなら、`~/.config/mitsutools/config.toml` をリンクする（アプリを開く前でも後でもよい）。

dotfiles の Brewfile で管理するなら、次の 2 行を足します。

```ruby
tap "mitsuoka0423/tools", "https://github.com/mitsuoka0423/tools"
cask "mitsu-tools"
```

信頼（`brew trust --cask mitsuoka0423/tools/mitsu-tools`）は、Brewfile には書けないので、新しい Mac では 1 回だけ手で実行します。

## いつものリリース

1. `MitsuTools.xcodeproj/project.pbxproj` の `MARKETING_VERSION`（2 か所）を上げて、コミットして push する。

   ```sh
   git commit -am "chore(mitsutools): bump version to 1.1"
   git push origin main
   ```

2. 同じ版のタグを付けて push する。タグと `MARKETING_VERSION` が違うと、ワークフローは最初に止まります。

   ```sh
   git tag mitsutools-v1.1
   git push origin mitsutools-v1.1
   ```

3. 終わるまで見守る（公証の待ち時間を含めて 5 分ほど）。

   ```sh
   gh run watch -R mitsuoka0423/tools
   ```

   ジョブが始まらないまま 15 分で取り消され、注釈が「The job was not acquired by Runner of type hosted」のときは、ホステッドランナー（`xcode-27`）を取得できなかったのです（2026-12-22 に、2 回続けて起きました）。再実行を待たず、下の「手元の Mac から出すとき」で出します。

4. 終わったら、ワークフローが main に積んだ cask のコミットを取り込む。

   ```sh
   git pull
   ```

## はじめに一度だけ行う準備

### GitHub Secrets

`mitsuoka0423/tools` の Secrets に、次の 5 つを登録します。値はどれも秘密の情報です。書き出したファイルは、登録したらすぐに消してください。

| Secret | 中身 |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | Developer ID Application 証明書（秘密鍵つき .p12）を base64 にしたもの |
| `DEVELOPER_ID_CERT_PASSWORD` | 上の .p12 を書き出したときのパスワード |
| `NOTARY_KEY_P8` | App Store Connect API キー（.p8）の中身 |
| `NOTARY_KEY_ID` | 上の API キーの Key ID |
| `NOTARY_ISSUER_ID` | App Store Connect の Issuer ID |

```sh
R=mitsuoka0423/tools
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERT_P12_BASE64 -R $R
gh secret set DEVELOPER_ID_CERT_PASSWORD -R $R
gh secret set NOTARY_KEY_P8 -R $R < AuthKey_XXXXXXXXXX.p8
gh secret set NOTARY_KEY_ID -R $R --body XXXXXXXXXX
gh secret set NOTARY_ISSUER_ID -R $R
rm DeveloperID.p12 AuthKey_XXXXXXXXXX.p8
```

## 手元の Mac から出すとき

CI が使えないとき（ランナーを取得できず取り消されたときなど）は、`./scripts/release.sh` で同じことができます。手元には、Xcode 27 以降（macOS 27 の SDK）、Developer ID 証明書、notarytool の認証プロファイル `notary`、`gh` のログインが必要です。このスクリプトは、cask のコミットを main に push してから、タグを GitHub Release と同時に作るので、CI のリリースは動きません。

スクリプトは、手元にタグがあると止まります。CI を動かすためにタグを push 済みで、Release ができていないときは、リモートと手元のタグを消してから実行します（タグは、Release と同時に作り直されます）。

```sh
git push origin :refs/tags/mitsutools-v1.1
git tag -d mitsutools-v1.1
./scripts/release.sh
```

Release まで作った版は、取り消さないでください。出さないと決めた版（欠番）は、タグだけが残るので、消してかまいません。

zip と cask の更新までで止めたいときは、`SKIP_PUBLISH=1` を付けます（コミット・push・Release 作成はしません）。

```sh
SKIP_PUBLISH=1 ./scripts/release.sh
```

署名だけ確かめたいときは、公証を飛ばせます（できた .app はほかの Mac では開けません）。

```sh
SKIP_NOTARIZE=1 ./scripts/build-notarized.sh
```

## Sparkle をやめたあとに、手で片付けるもの

リポジトリの中身（Sparkle の依存、appcast、Cloudflare Pages の配信）は消してあります。次のものは、リポジトリの外にあるので、不要になったら手で消してください。

- GitHub Secrets：`MITSUTOOLS_SPARKLE_ED_PRIVATE_KEY`、`CLOUDFLARE_API_TOKEN`、`CLOUDFLARE_ACCOUNT_ID`（ほかのツールで使っていなければ）
- Cloudflare Pages のプロジェクト `mitsutools` とカスタムドメイン `mitsutools.spleeing.com`（古い版の Sparkle が確かめに来る appcast もここにあります。更新を受ける Mac がなくなってから消してください）
- キーチェーンの Sparkle の EdDSA 秘密鍵（アカウント `mitsutools`）

## 注意

- アクセシビリティの許可は、アプリの署名ごとに記録されます。開発用ビルド（Apple Development）から配信版（Developer ID）に入れ替えたときは、もう一度オンにしてください。
- ログイン項目に開発用ビルドが登録されているときは、配信版を開いてから設定の「ログイン時に開く」を入れ直してください。
- cask は `depends_on macos: :golden_gate`（macOS 27 以上）です。アプリの最低対応バージョンと合わせています。変えるときは、プロジェクト・cask・README・この文書・CI のイメージを揃えてください。

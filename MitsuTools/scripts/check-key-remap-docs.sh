#!/bin/bash
# キーの置き換えと最低対応 OS について、実装とドキュメントの記述が合っているかを確かめる。
# アプリ全体はビルドせず、必要なソースと確認用のコードだけをコンパイルして実行する。
#   ./scripts/check-key-remap-docs.sh             # すべて
#   TEXT_ONLY=1 ./scripts/check-key-remap-docs.sh # コンパイルなしの確認だけ（Mac 以外でも動く）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$ROOT/.." && pwd)"
SRC="$ROOT/MitsuTools"
README="$REPO/README.md"
RELEASE="$ROOT/docs/RELEASE.md"
FAILED=0
ok() { echo "ok   $1"; }
ng() { echo "FAIL $1"; FAILED=1; }
has() { if grep -qF -- "$2" "$1"; then ok "$3"; else ng "$3（$(basename "$1") に「$2」がない）"; fi; }

# --- 最低対応 OS：プロジェクトの値を正として、ほかを比べる ---
TARGETS="$(sed -nE 's/.*MACOSX_DEPLOYMENT_TARGET = ([0-9]+)\.[0-9]+;.*/\1/p' "$ROOT/MitsuTools.xcodeproj/project.pbxproj" | sort -u)"
case "$TARGETS" in
  26) SYMBOL=tahoe; NAME=Tahoe ;;
  27) SYMBOL=golden_gate; NAME="Golden Gate" ;;
  *) echo "FAIL 最低対応 OS が 1 つに決まらないか、この確認が知らない版: $TARGETS"; exit 1 ;;
esac
has "$REPO/Casks/mitsu-tools.rb" "depends_on macos: :$SYMBOL" "cask の最低対応 OS"
has "$README" "macOS $TARGETS（$NAME）以上が必要です" "README の最低対応 OS"
has "$RELEASE" "depends_on macos: :$SYMBOL\`（macOS $TARGETS 以上）" "RELEASE.md の最低対応 OS"
if [ "$TARGETS" = 27 ]; then
  has "$REPO/.github/workflows/mitsutools-release.yml" "runs-on: xcode-27" "リリース用 CI のイメージ"
  has "$RELEASE" "Xcode 27 以降" "RELEASE.md の Xcode の版"
fi

# --- 権限：「アクセシビリティだけ」「entitlements なし」という記述と実装 ---
FORBIDDEN='CGRequestListenEventAccess|IOHIDManager|IOHIDDeviceOpen|IOHIDRequestAccess|\.listenOnly|hidutil'
if grep -rnE --include='*.swift' "$FORBIDDEN" "$SRC" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' | grep -vE '//.*('"$FORBIDDEN"')'; then
  ng "入力監視を求める API が使われている"
else
  ok "入力監視を求める API を使っていない"
fi
if grep -q '<key>' "$ROOT/MitsuTools.entitlements"; then ng "entitlements が空でない"; else ok "entitlements は空"; fi
if grep -qE 'NSLog|print\(|URLSession|UserDefaults|FileManager|\.write' "$SRC/KeyRemap/KeyRemapEngine.swift"; then
  ng "KeyRemapEngine が、保存・送信・ログ出力をしている"
else
  ok "KeyRemapEngine は、押したキーを保存・送信・ログ出力しない"
fi
PANE="$(sed -nE 's/.*settingsPaneName = "(.*)".*/\1/p' "$SRC/Core/Accessibility.swift")"
[ -n "$PANE" ] || ng "settingsPaneName が見つからない"
has "$README" "プライバシーとセキュリティ › $PANE" "README の権限の項目名"
has "$RELEASE" "プライバシーとセキュリティ › $PANE" "RELEASE.md の権限の項目名"

# --- 機能の説明 ---
MODULE="$SRC/KeyRemap/KeyRemapModule.swift"
TITLE="$(sed -nE 's/.*let title = "(.*)".*/\1/p' "$MODULE")"
grep -q 'let isExperimental = true' "$MODULE" && TITLE="$TITLE（試験中）"
has "$README" "設定の「$TITLE」でオン" "README の機能名"
SECONDS_LIMIT="$(sed -nE 's/.*aloneTimeout: UInt64 = ([0-9]+)_000_000_000.*/\1/p' "$SRC/KeyRemap/KeyRemapEngine.swift")"
[ -n "$SECONDS_LIMIT" ] || ng "aloneTimeout が見つからない"
has "$README" "$SECONDS_LIMIT 秒以内" "README の単独押しの時間"
has "$MODULE" "$SECONDS_LIMIT 秒以内" "設定画面の単独押しの時間"
MODIFIER_PATH="システム設定 › キーボード › キーボードショートカット › 修飾キー"
has "$README" "$MODIFIER_PATH" "README の修飾キーの案内"
has "$MODULE" "$MODIFIER_PATH" "設定画面の修飾キーの案内"
for KEY in $(sed -nE '/func exportConfig/,/^    }/s/.*\("([a-z_]+)",.*/\1/p' "$MODULE"); do
  has "$README" "$KEY = [" "README の設定項目 $KEY"
done

# --- キーの名前とルールの例（実装を動かして確かめる）---
if [ "${TEXT_ONLY:-0}" != 1 ]; then
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  cp "$ROOT/scripts/KeyRemapDocsCheck.swift" "$TMP/main.swift"
  swiftc -o "$TMP/check" "$TMP/main.swift" "$SRC/Core/Shortcut.swift" "$SRC/KeyRemap/KeyRemapEngine.swift"
  "$TMP/check" "$README" "$SRC/Core/ConfigFile.swift" "$MODULE" "$SRC/KeyRemap/KeyRemapEngine.swift" || FAILED=1
fi
exit "$FAILED"

#!/bin/bash
# キーの置き換えの規則（設定ファイルの書式・表の引き当て）と、設定画面のメニューで選べるキーを確かめる。
# アプリ全体はビルドせず、ソースと確認用のコードだけをコンパイルして実行する。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/scripts/KeyRemapRulesCheck.swift" "$TMP/main.swift"
swiftc -O -o "$TMP/check" "$TMP/main.swift" \
  "$ROOT/MitsuTools/KeyRemap/KeyRemapEngine.swift" \
  "$ROOT/MitsuTools/KeyRemap/KeyChoices.swift" \
  "$ROOT/MitsuTools/Core/Shortcut.swift"
"$TMP/check"

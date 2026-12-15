#!/bin/bash
# BlockRestorer（選択文字列への改行の入れ直し）の純粋な部分を、実測の座標で確かめる。
# アプリ全体はビルドせず、2 つのソースと確認用のコードだけをコンパイルして実行する。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/scripts/BlockRestorerCheck.swift" "$TMP/main.swift"
swiftc -O -o "$TMP/check" "$TMP/main.swift" \
  "$ROOT/MitsuTools/AutoCopy/BlockRestorer.swift" \
  "$ROOT/MitsuTools/AutoCopy/SelectionReader.swift"
"$TMP/check"

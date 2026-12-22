#!/bin/bash
# BookmarkReader（Chrome 系のブックマークの読み込み）を、偽のデータで確かめる。
# アプリ全体はビルドせず、ソース 1 つと確認用のコードだけをコンパイルして実行する。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/scripts/BookmarkReaderCheck.swift" "$TMP/main.swift"
swiftc -O -o "$TMP/check" "$TMP/main.swift" "$ROOT/MitsuTools/Bookmarks/BookmarkReader.swift" -lsqlite3
BOOKMARK_TEST_DIR="$TMP/data" "$TMP/check"

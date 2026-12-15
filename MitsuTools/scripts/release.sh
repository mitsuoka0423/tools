#!/bin/bash
# 配信リリースを 1 コマンドで行う（手元の Mac から出すとき用）。
# 通常は mitsutools-v タグの push で GitHub Actions（.github/workflows/mitsutools-release.yml）が同じ処理を行う。
# 手順の正本は docs/RELEASE.md。
#   ビルド → Developer ID 署名 → 公証 → staple → zip → Homebrew の cask（Casks/mitsu-tools.rb）の更新
#   → cask をコミットして push → GitHub Release 作成
#
# 前提:
#   - Developer ID Application 証明書（チーム L89Y496GWR）と notarytool プロファイル "notary"
#   - gh auth login 済み
#
# 使い方:
#   ./scripts/release.sh                  # MARKETING_VERSION から版を決める
#   SKIP_BUILD=1 ./scripts/release.sh     # build/export に公証済み .app がある前提でビルドを飛ばす
#   SKIP_PUBLISH=1 ./scripts/release.sh   # zip と cask の更新まで（コミット・push・Release 作成はしない）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# cask はリポジトリの直下に置く（tap としてそのまま使える）
REPO_ROOT="$(git rev-parse --show-toplevel)"
CASK="$REPO_ROOT/Casks/mitsu-tools.rb"
PBXPROJ="MitsuTools.xcodeproj/project.pbxproj"
VERSION="$(grep -m1 -E 'MARKETING_VERSION = [0-9]' "$PBXPROJ" | sed -E 's/.*MARKETING_VERSION = ([0-9.]+);.*/\1/')"
[ -n "$VERSION" ] || { echo "MARKETING_VERSION を取得できません" >&2; exit 1; }
# このリポジトリにはほかのツールも入るので、タグにツール名を付ける
TAG="mitsutools-v$VERSION"
APP="$ROOT/build/export/MitsuTools.app"
DIST="$ROOT/dist"
ZIP_NAME="MitsuTools-$VERSION.zip"

fail() { echo "前提が不足: $1" >&2; exit 1; }
[ -f "$CASK" ] || fail "cask が見つからない: $CASK"
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application" \
    || fail "Developer ID Application 証明書が見つからない"
fi
if [ "${SKIP_PUBLISH:-0}" != "1" ]; then
  command -v gh >/dev/null && gh auth status >/dev/null 2>&1 || fail "gh 未認証（gh auth login）"
  git rev-parse "$TAG" >/dev/null 2>&1 && fail "タグ $TAG は既にある（MARKETING_VERSION を上げてください）"
fi

echo "==> リリース版: $VERSION ($TAG)"

# --- 1) 公証済み .app ---------------------------------------------------
if [ "${SKIP_BUILD:-0}" = "1" ] && [ -d "$APP" ]; then
  echo "==> ビルド省略（既存 $APP を使用）"
else
  ./scripts/build-notarized.sh
fi
[ -d "$APP" ] || fail "公証済み .app が見つからない: $APP"

# --- 2) zip と、cask の version / sha256 --------------------------------
rm -rf "$DIST"
mkdir -p "$DIST"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$ZIP_NAME"
SHA256="$(shasum -a 256 "$DIST/$ZIP_NAME" | awk '{print $1}')"
VERSION="$VERSION" SHA256="$SHA256" perl -pi -e \
  's/^(\s*version\s+)"[^"]+"/$1"$ENV{VERSION}"/; s/^(\s*sha256\s+)"[0-9a-f]{64}"/$1"$ENV{SHA256}"/' "$CASK"
grep -q "version \"$VERSION\"" "$CASK" && grep -q "sha256 \"$SHA256\"" "$CASK" \
  || fail "cask の version / sha256 を更新できなかった: $CASK"
echo "==> Casks/mitsu-tools.rb を更新 (version ${VERSION}, sha256 ${SHA256})"

[ "${SKIP_PUBLISH:-0}" = "1" ] && { echo "SKIP_PUBLISH=1 のためここで終了"; exit 0; }

# --- 3) cask をコミットして push し、GitHub Release を作る ----------------
git add "$CASK"
git commit -m "chore(mitsutools): release $VERSION cask"
git push origin main
# タグは Release と同時に作る。先にタグだけ push すると、CI のリリースが動いてしまう
gh release create "$TAG" "$DIST/$ZIP_NAME" --target "$(git rev-parse HEAD)" \
  --title "MitsuTools $VERSION" --generate-notes
git fetch origin tag "$TAG"

echo "完了: ${VERSION} を配信しました (brew upgrade --cask mitsu-tools で更新できます)"

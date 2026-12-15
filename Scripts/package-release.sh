#!/bin/zsh
set -euo pipefail

readonly SCRIPT_DIR="${0:A:h}"
readonly ROOT="${SCRIPT_DIR:h}"
readonly VERSION="$(/usr/bin/tr -d '[:space:]' < "$ROOT/VERSION")"
readonly EXPECTED_TAG="v$VERSION"
readonly PUBLISHED_DIR="$ROOT/release/$EXPECTED_TAG"

fail() {
  echo "リリース作成失敗: $1" >&2
  exit 1
}

[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$' ]] || fail "VERSIONの形式が不正です。"
for parent in "$ROOT/build" "$ROOT/release"; do
  [[ ! -L "$parent" ]] || fail "ビルド・配布先にシンボリックリンクは使用できません。"
  [[ ! -e "$parent" || -d "$parent" ]] || fail "ビルド・配布先がディレクトリではありません。"
done
[[ "$(/usr/bin/uname -s)" == "Darwin" ]] || fail "リリースはmacOS上で作成してください。"
/usr/bin/git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || fail "Gitリポジトリではありません。"
[[ -z "$(/usr/bin/git -C "$ROOT" status --porcelain)" ]] || fail "未コミットまたは未追跡の変更があります。"
readonly CURRENT_TAG="$(/usr/bin/git -C "$ROOT" describe --tags --exact-match HEAD 2>/dev/null || true)"
[[ "$CURRENT_TAG" == "$EXPECTED_TAG" ]] || fail "現在のコミットに$EXPECTED_TAGタグがありません。"
[[ "$(/usr/bin/git -C "$ROOT" cat-file -t "$EXPECTED_TAG")" == "tag" ]] || fail "軽量タグではなく署名付き注釈タグが必要です。"
/usr/bin/git -C "$ROOT" verify-tag "$EXPECTED_TAG" >/dev/null 2>&1 || fail "タグ署名を検証できません。"

[[ -z "${TABORA_BUILD_OUTPUT_DIR:-}" ]] || fail "Release作成では出力先を外部から指定できません。"
[[ ! -e "$PUBLISHED_DIR" && ! -L "$PUBLISHED_DIR" ]] || fail "既存のRelease成果物は上書きしません。"
"$SCRIPT_DIR/developer-id.zsh"
"$SCRIPT_DIR/audit-distribution.py" --repo --tag "$EXPECTED_TAG"
source "$SCRIPT_DIR/developer-id.zsh"
CERTIFICATE_SHA1=$(tabora_signing_identity)
readonly SOURCE_REVISION="$(git -C "$ROOT" rev-parse HEAD)"
readonly BUILD_WORK="$ROOT/build/notary-$SOURCE_REVISION-$CERTIFICATE_SHA1"
readonly IMAGE="$BUILD_WORK/Tabora.dmg"
umask 077
mkdir -p "$ROOT/build" "$ROOT/release"
[[ ! -L "$BUILD_WORK" && ! -L "$IMAGE" ]] || fail "公証作業領域が不正です。"
mkdir -p "$BUILD_WORK"
if [[ ! -f "$IMAGE" ]]; then
  [[ ! -e "$BUILD_WORK/submitted.sha256" ]] || fail "公証申請時のDMGが見つかりません。"
  job=$(mktemp -d "$BUILD_WORK/build.XXXXXX")
  TABORA_BUILD_OUTPUT_DIR="$job/output" "$SCRIPT_DIR/build-official.sh"
  "$SCRIPT_DIR/create-dmg.sh" "$job/output/Tabora Installer.app" "$job/Tabora.dmg" official
  mv -n "$job/Tabora.dmg" "$IMAGE"
fi
readonly RELEASE_DIR=$(mktemp -d "$BUILD_WORK/assets.XXXXXX")
readonly ARCHIVE="$RELEASE_DIR/Tabora-$VERSION.dmg"
readonly CHECKSUM_FILE="$RELEASE_DIR/Tabora-$VERSION.sha256"
readonly MANIFEST="$RELEASE_DIR/release-manifest.json"
"$SCRIPT_DIR/notarize.sh" "$IMAGE" "$ARCHIVE"
readonly ARCHIVE_SHA256="$(/usr/bin/shasum -a 256 "$ARCHIVE" | /usr/bin/awk '{print $1}')"
echo "$ARCHIVE_SHA256  $(/usr/bin/basename "$ARCHIVE")" > "$CHECKSUM_FILE"

/usr/bin/plutil -create xml1 "$MANIFEST"
/usr/bin/plutil -insert version -string "$VERSION" "$MANIFEST"
/usr/bin/plutil -insert tag -string "$EXPECTED_TAG" "$MANIFEST"
/usr/bin/plutil -insert sourceCommit -string "$SOURCE_REVISION" "$MANIFEST"
/usr/bin/plutil -insert bundleIdentifier -string "dev.pent.Tabora" "$MANIFEST"
/usr/bin/plutil -insert architectures -json '["arm64","x86_64"]' "$MANIFEST"
/usr/bin/plutil -insert teamIdentifier -string "$TABORA_TEAM_ID" "$MANIFEST"
/usr/bin/plutil -insert installerIdentifier -string dev.pent.Tabora.installer "$MANIFEST"
/usr/bin/plutil -insert build -integer "$(/bin/cat "$ROOT/BUILD_NUMBER")" "$MANIFEST"
/usr/bin/plutil -insert certificateSHA1 -string "$CERTIFICATE_SHA1" "$MANIFEST"
/usr/bin/plutil -insert archiveName -string "$(/usr/bin/basename "$ARCHIVE")" "$MANIFEST"
/usr/bin/plutil -insert archiveSHA256 -string "$ARCHIVE_SHA256" "$MANIFEST"
/usr/bin/plutil -convert json "$MANIFEST"
/usr/bin/plutil -p "$MANIFEST" >/dev/null

"$SCRIPT_DIR/audit-distribution.py" "$CHECKSUM_FILE" "$MANIFEST"
[[ ! -e "$PUBLISHED_DIR" && ! -L "$PUBLISHED_DIR" ]]
mv -n "$RELEASE_DIR" "$PUBLISHED_DIR"
echo "Release assets: $PUBLISHED_DIR"
echo "SHA-256: $ARCHIVE_SHA256"

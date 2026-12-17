#!/bin/zsh
set -euo pipefail
# The private notarization workspace uses 077. The installed bundle must also
# be readable and executable by other users of /Applications.
umask 022

readonly SCRIPT_DIR="${0:A:h}"
readonly ROOT="${SCRIPT_DIR:h}"
readonly EDITION="${1:-}"
readonly VERSION_FILE="$ROOT/VERSION"
readonly BUILD_NUMBER_FILE="$ROOT/BUILD_NUMBER"
readonly OFFICIAL_CONFIG="$ROOT/Config/OfficialSigning.plist"
readonly LOCALIZATION_ROOT="$ROOT/Sources/Tabora/Resources"

fail() {
  echo "エラー: $1" >&2
  exit 1
}

[[ "$(/usr/bin/uname -s)" == "Darwin" ]] || fail "TaboraはmacOS上でビルドしてください。"
[[ -f "$ROOT/Package.swift" ]] || fail "プロジェクトルートを確認できません。"
[[ "$EDITION" == "community" || "$EDITION" == "official" || "$EDITION" == "preview" ]] || \
  fail "build-app.shにはcommunity、previewまたはofficialを指定してください。"
[[ -f "$VERSION_FILE" && -f "$BUILD_NUMBER_FILE" ]] || fail "バージョンファイルがありません。"

readonly VERSION="$(/usr/bin/tr -d '[:space:]' < "$VERSION_FILE")"
readonly BUILD_NUMBER="$(/usr/bin/tr -d '[:space:]' < "$BUILD_NUMBER_FILE")"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$' ]] || fail "VERSIONの形式が不正です。"
[[ "$BUILD_NUMBER" =~ '^[1-9][0-9]*$' ]] || fail "BUILD_NUMBERは1以上の整数にしてください。"

if [[ "$EDITION" == "official" ]]; then
  source "$SCRIPT_DIR/developer-id.zsh"
  CERTIFICATE_SHA1="$(tabora_signing_identity)" || fail "Developer IDを確認してください。"
  readonly SIGNING_GENERATION="developerID-v1"
  readonly APP_NAME="Tabora"
  readonly DISPLAY_NAME="Tabora"
  readonly BUNDLE_ID="dev.pent.Tabora"
  readonly OUTPUT_DIR="${TABORA_BUILD_OUTPUT_DIR:-$ROOT/build/official}"
elif [[ "$EDITION" == preview ]]; then
  readonly APP_NAME="Tabora"
  readonly DISPLAY_NAME="Tabora Preview"
  readonly BUNDLE_ID="dev.pent.Tabora.preview"
  readonly SIGNING_GENERATION="preview-v1"
  readonly OUTPUT_DIR="${TABORA_BUILD_OUTPUT_DIR:-$ROOT/build/preview}"
else
  readonly SIGNING_GENERATION="adhoc-v1"
  readonly APP_NAME="Tabora Community"
  readonly DISPLAY_NAME="Tabora Community"
  readonly BUNDLE_ID="dev.pent.Tabora.community"
  readonly OUTPUT_DIR="${TABORA_BUILD_OUTPUT_DIR:-$ROOT/build/community}"
fi

readonly APP="$OUTPUT_DIR/$APP_NAME.app"
readonly INFO_PLIST="$APP/Contents/Info.plist"
readonly SWIFT_BIN="$(/usr/bin/xcrun --find swift)"
[[ -x "$SWIFT_BIN" ]] || fail "Swiftツールチェーンが見つかりません。"

SOURCE_REVISION="unversioned"
SOURCE_DIRTY="false"
if /usr/bin/git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if SOURCE_REVISION_CANDIDATE="$(/usr/bin/git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null)"; then
    SOURCE_REVISION="$SOURCE_REVISION_CANDIDATE"
  fi
  if [[ -n "$(/usr/bin/git -C "$ROOT" status --porcelain --untracked-files=normal)" ]]; then
    SOURCE_DIRTY="true"
  fi
fi
[[ "$SOURCE_REVISION" == "unversioned" || "$SOURCE_REVISION" =~ '^[0-9a-f]{40}$' ]] || \
  fail "ソースリビジョンを検証できません。"
if [[ "$EDITION" == "official" ]]; then
  [[ "$SOURCE_REVISION" != "unversioned" ]] || fail "公式版はGit管理されたソースからビルドしてください。"
  [[ "$SOURCE_DIRTY" == "false" ]] || fail "公式版は未コミット・未追跡の変更がない状態でビルドしてください。"
fi
readonly SOURCE_REVISION SOURCE_DIRTY

echo "Building Tabora $VERSION ($EDITION)..."
cd "$ROOT"
# Never erase an existing build or the shared developer cache.
[[ "$OUTPUT_DIR" == /* && ! -e "$OUTPUT_DIR" && ! -L "$OUTPUT_DIR" ]] || \
  fail "出力先は未使用の絶対パスを指定してください。TABORA_BUILD_OUTPUT_DIRで変更できます。"
/bin/mkdir -p "${OUTPUT_DIR:h}"
/bin/mkdir "$OUTPUT_DIR"
# Pass the SDK to the final linker as well as the Swift compiler. AppKit uses
# the linked SDK to select the native appearance of controls.
source "$SCRIPT_DIR/macos-link-settings.zsh"
# Share local Community compiler output across separately packaged builds.
# Official builds always compile in their dedicated output directory.
SCRATCH_DIR="$OUTPUT_DIR/swift-build"
if [[ "$EDITION" == "community" ]]; then
  SCRATCH_DIR="$ROOT/.build/community-release"
fi
SWIFT_BUILD_ARGS=(-c release --scratch-path "$SCRATCH_DIR" "${MACOS_LINK_FLAGS[@]}")
if [[ "$EDITION" != "community" ]]; then
  SWIFT_BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
if [[ "$EDITION" == community ]]; then
  "$SWIFT_BIN" build "${SWIFT_BUILD_ARGS[@]}" --product Tabora
else
  "$SWIFT_BIN" build "${SWIFT_BUILD_ARGS[@]}"
fi

readonly BIN_DIR="$("$SWIFT_BIN" build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
readonly BIN="$BIN_DIR/Tabora"
[[ -f "$BIN" ]] || fail "ビルド済み実行ファイルが見つかりません。"

# AppKit selects native control behavior from the executable's linked SDK.
# Check each slice, since a universal bundle has one Info.plist for both.
readonly SELECTED_SDK="$(/usr/bin/xcrun --sdk macosx --show-sdk-version)"
architectures="$(/usr/bin/lipo -archs "$BIN")" || fail "実行ファイルのアーキテクチャを取得できません。"
[[ -n "$architectures" ]] || fail "実行ファイルに検証対象のアーキテクチャがありません。"
for arch in ${=architectures}; do
  /usr/bin/xcrun vtool -arch "$arch" -show-build "$BIN" | \
    /usr/bin/awk -v minimum="$MINIMUM_MACOS_VERSION" -v sdk="$SELECTED_SDK" '
      function normalized(v) { sub(/(\.0)+$/, "", v); return v }
      $1 == "minos" { minOK = normalized($2) == normalized(minimum) }
      $1 == "sdk" { sdkOK = normalized($2) == normalized(sdk) }
      END { exit !(minOK && sdkOK) }
    ' || fail "$arch の最低OSまたはリンクしたSDKがビルド設定と一致しません。"
done

/bin/mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Keep debug paths in the local build products only. Sign the packaged copy below.
/usr/bin/xcrun strip -S -o "$APP/Contents/MacOS/Tabora" "$BIN"
"$SCRIPT_DIR/audit-distribution.py" "$APP/Contents/MacOS/Tabora"
/bin/cp "$LOCALIZATION_ROOT/Tabora.icns" "$APP/Contents/Resources/"
/bin/cp "$LOCALIZATION_ROOT/TaboraFont-Regular.otf" "$APP/Contents/Resources/"
for LANGUAGE in ja en ko zh-Hans zh-Hant; do
  LANGUAGE_DIRECTORY="$LOCALIZATION_ROOT/$LANGUAGE.lproj"
  [[ -f "$LANGUAGE_DIRECTORY/Localizable.strings" ]] || \
    fail "$LANGUAGEのLocalizable.stringsがありません。"
  [[ -f "$LANGUAGE_DIRECTORY/InfoPlist.strings" ]] || \
    fail "$LANGUAGEのInfoPlist.stringsがありません。"
  /bin/cp -R "$LANGUAGE_DIRECTORY" "$APP/Contents/Resources/"
done

/usr/bin/plutil -create xml1 "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleName -string "$DISPLAY_NAME" "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleDisplayName -string "$DISPLAY_NAME" "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleIdentifier -string "$BUNDLE_ID" "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleVersion -string "$BUILD_NUMBER" "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleShortVersionString -string "$VERSION" "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleExecutable -string Tabora "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleIconFile -string Tabora.icns "$INFO_PLIST"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleDevelopmentRegion -string ja "$INFO_PLIST"
/usr/bin/plutil -insert CFBundleLocalizations -json \
  '["ja","en","ko","zh-Hans","zh-Hant"]' "$INFO_PLIST"
/usr/bin/plutil -insert LSMinimumSystemVersion -string "$MINIMUM_MACOS_VERSION" "$INFO_PLIST"
/usr/bin/plutil -insert LSUIElement -bool YES "$INFO_PLIST"
# Mutual exclusion is scoped to the logged-in user, not all users of this Mac.
/usr/bin/plutil -insert TaboraGeneration -integer 1 "$INFO_PLIST"
/usr/bin/plutil -insert TaboraSigning -string "$SIGNING_GENERATION" "$INFO_PLIST"
/usr/bin/plutil -insert NSHighResolutionCapable -bool YES "$INFO_PLIST"
/usr/bin/plutil -insert NSSupportsAutomaticGraphicsSwitching -bool YES "$INFO_PLIST"
/usr/bin/plutil -insert NSSupportsSuddenTermination -bool YES "$INFO_PLIST"
/usr/bin/plutil -insert NSAccessibilityUsageDescription -string \
  "ウィンドウを移動・サイズ変更してスナップ配置するために使用します。" "$INFO_PLIST"
/usr/bin/plutil -insert NSScreenCaptureUsageDescription -string \
  "有効にすると、配置候補とMission Controlのグループにウィンドウのプレビュー画像を表示します。" "$INFO_PLIST"
/usr/bin/plutil -insert TaboraEdition -string "$EDITION" "$INFO_PLIST"
/usr/bin/plutil -insert TaboraSourceRevision -string "$SOURCE_REVISION" "$INFO_PLIST"
if [[ "$SOURCE_DIRTY" == "true" ]]; then
  /usr/bin/plutil -insert TaboraSourceDirty -bool YES "$INFO_PLIST"
else
  /usr/bin/plutil -insert TaboraSourceDirty -bool NO "$INFO_PLIST"
fi

if [[ "$EDITION" == "official" ]]; then
  [[ -f "$OFFICIAL_CONFIG" ]] || fail "Config/OfficialSigning.plistがありません。"
  readonly CONFIG_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :BundleIdentifier' "$OFFICIAL_CONFIG")"
  [[ "$CONFIG_BUNDLE_ID" == "$BUNDLE_ID" ]] || fail "Bundle IDが一致しません。"
  /usr/bin/codesign --force --options runtime --timestamp --sign "$CERTIFICATE_SHA1" --identifier "$BUNDLE_ID" "$APP"
  tabora_verify_id "$APP" "$BUNDLE_ID" || fail "Developer ID署名を検証できません。"
else
  /usr/bin/codesign --force --options runtime --timestamp=none \
    --sign - --identifier "$BUNDLE_ID" "$APP"
fi

/usr/bin/codesign --verify --strict --verbose=2 "$APP"
echo "完成: $APP"
if [[ "$EDITION" != community ]]; then
  "$SCRIPT_DIR/build-installer.sh" "$APP" "$BIN_DIR/TaboraInstaller" "$EDITION"
fi

#!/bin/zsh
set -euo pipefail

readonly SCRIPT_DIR="${0:A:h}"
readonly ROOT="${SCRIPT_DIR:h}"
readonly APP="${1:-$ROOT/build/official/Tabora.app}"
readonly CONFIG="$ROOT/Config/OfficialSigning.plist"

fail() {
  echo "検証失敗: $1" >&2
  exit 1
}

[[ "$(/usr/bin/uname -s)" == "Darwin" ]] || fail "検証はmacOS上で実行してください。"
[[ -d "$APP" ]] || fail "Tabora.appが見つかりません: $APP"
[[ -f "$CONFIG" ]] || fail "公式署名設定がありません。"

readonly EXPECTED_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :BundleIdentifier' "$CONFIG")"
source "$SCRIPT_DIR/developer-id.zsh"
[[ "$EXPECTED_BUNDLE_ID" == "dev.pent.Tabora" ]] || fail "予期しないBundle IDです。"
[[ "$(plutil -extract TaboraGeneration raw -o - "$APP/Contents/Info.plist")" == 1 &&
   "$(plutil -extract TaboraSigning raw -o - "$APP/Contents/Info.plist")" == developerID-v1 ]] || fail "世代情報が一致しません。"
[[ "$(plutil -extract CFBundleName raw -o - "$APP/Contents/Info.plist")" == Tabora &&
   "$(plutil -extract CFBundleDisplayName raw -o - "$APP/Contents/Info.plist")" == Tabora ]] || fail "公式版のアプリ名が不正です。"
readonly ACTUAL_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" == "$(<"$ROOT/BUILD_NUMBER")" ]] || fail "ビルド番号が一致しません。"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "$(<"$ROOT/VERSION")" ]] || fail "バージョンが一致しません。"
readonly ACTUAL_EDITION="$(/usr/libexec/PlistBuddy -c 'Print :TaboraEdition' "$APP/Contents/Info.plist")"
readonly ACTUAL_SOURCE_REVISION="$(/usr/libexec/PlistBuddy -c 'Print :TaboraSourceRevision' "$APP/Contents/Info.plist")"
readonly ACTUAL_SOURCE_DIRTY="$(/usr/libexec/PlistBuddy -c 'Print :TaboraSourceDirty' "$APP/Contents/Info.plist")"
[[ "$ACTUAL_BUNDLE_ID" == "$EXPECTED_BUNDLE_ID" ]] || fail "Bundle IDが公式設定と一致しません。"
[[ "$ACTUAL_EDITION" == "official" ]] || fail "公式Editionではありません。"
[[ "$ACTUAL_SOURCE_REVISION" =~ '^[0-9a-f]{40}$' ]] || fail "公式版のソースリビジョンが不正です。"
[[ "$ACTUAL_SOURCE_DIRTY" == "false" ]] || fail "未コミットのソースから作成された公式版です。"
[[ "$(/usr/bin/plutil -extract CFBundleIconFile raw "$APP/Contents/Info.plist")" == "Tabora.icns" ]] || fail "アプリアイコンの指定が不正です。"
/usr/bin/cmp -s "$ROOT/Sources/Tabora/Resources/Tabora.icns" "$APP/Contents/Resources/Tabora.icns" || fail "アプリアイコンが一致しません。"
/usr/bin/cmp -s "$ROOT/Sources/Tabora/Resources/TaboraFont-Regular.otf" "$APP/Contents/Resources/TaboraFont-Regular.otf" || \
  fail "設定タイトルの同梱フォントがソースと一致しません。"
for LANGUAGE in ja en ko zh-Hans zh-Hant; do
  LANGUAGE_DIRECTORY="$APP/Contents/Resources/$LANGUAGE.lproj"
  [[ -f "$LANGUAGE_DIRECTORY/Localizable.strings" ]] || \
    fail "$LANGUAGEのアプリ内翻訳が含まれていません。"
  [[ -f "$LANGUAGE_DIRECTORY/InfoPlist.strings" ]] || \
    fail "$LANGUAGEの権限説明翻訳が含まれていません。"
done

/usr/bin/codesign --verify --strict --verbose=4 "$APP"
ACTUAL_ARCHITECTURES="$(/usr/bin/lipo -archs "$APP/Contents/MacOS/Tabora")" || \
  fail "公式実行ファイルのアーキテクチャを取得できません。"
readonly ACTUAL_ARCHITECTURES
[[ "$ACTUAL_ARCHITECTURES" == "arm64 x86_64" || "$ACTUAL_ARCHITECTURES" == "x86_64 arm64" ]] || \
  fail "公式実行ファイルがUniversal 2（arm64/x86_64）ではありません。実際: $ACTUAL_ARCHITECTURES"
tabora_verify_id "$APP" "$EXPECTED_BUNDLE_ID" || fail "Developer ID、チーム、タイムスタンプを確認してください。"
echo "公式署名を検証しました。"

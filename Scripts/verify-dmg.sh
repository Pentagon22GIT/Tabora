#!/bin/zsh
set -euo pipefail
readonly DIR="${0:A:h}" IMAGE="${1:A}" MODE="${2:-official}"
[[ -f "$IMAGE" && ! -L "$IMAGE" ]]
if [[ "$MODE" != preview ]]; then
  [[ "$MODE" == official || "$MODE" == pending ]]
  source "$DIR/developer-id.zsh"
  tabora_verify_id "$IMAGE" dev.pent.Tabora.dmg
  if [[ "$MODE" == official ]]; then
    xcrun stapler validate "$IMAGE"
    spctl -a -t open --context context:primary-signature "$IMAGE"
  fi
fi
readonly MOUNT=$(mktemp -d "${TMPDIR:-/tmp}/TaboraCheck.XXXXXX")
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" "$IMAGE"
trap 'hdiutil detach -quiet "$MOUNT" || { print -u2 "DMGを手動で取り出してください: $MOUNT"; exit 1; }' EXIT
readonly INSTALLER="$MOUNT/Tabora Installer.app"
readonly APP="$INSTALLER/Contents/SharedSupport/Tabora.app"
[[ -d "$APP" && ! -L "$INSTALLER" && ! -L "$APP" ]]
codesign --verify --strict --deep "$INSTALLER"
codesign --verify --strict "$APP"
for bundle in "$INSTALLER" "$APP"; do
  [[ "$(plutil -extract CFBundleIconFile raw -o - "$bundle/Contents/Info.plist")" == Tabora.icns ]]
  cmp -s "$DIR/../Sources/Tabora/Resources/Tabora.icns" "$bundle/Contents/Resources/Tabora.icns"
  for language in ja en ko zh-Hans zh-Hant; do
    cmp -s "$DIR/../Sources/Tabora/Resources/$language.lproj/Localizable.strings" \
      "$bundle/Contents/Resources/$language.lproj/Localizable.strings"
  done
done
"$DIR/audit-distribution.py" "$INSTALLER"
readonly INFO="$INSTALLER/Contents/Info.plist"
[[ "$(plutil -extract CFBundleVersion raw -o - "$INFO")" == "$(/bin/cat "$DIR/../BUILD_NUMBER")" ]]
[[ "$(plutil -extract CFBundleShortVersionString raw -o - "$INFO")" == "$(/bin/cat "$DIR/../VERSION")" ]]
for binary in "$INSTALLER/Contents/MacOS/TaboraInstaller" "$APP/Contents/MacOS/Tabora"; do
  archs=$(lipo -archs "$binary")
  [[ "$archs" == 'arm64 x86_64' || "$archs" == 'x86_64 arm64' ]]
done
if [[ "$MODE" == preview ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$INFO")" == dev.pent.Tabora.preview.installer ]]
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")" == dev.pent.Tabora.preview ]]
else
  tabora_verify_id "$INSTALLER" dev.pent.Tabora.installer
  # Inspect the actual DER chain of all three signatures before submission,
  # after stapling and again from the downloaded release.
  certdir=$(mktemp -d "${TMPDIR:-/tmp}/TaboraCertificates.XXXXXX")
  index=0
  for signed in "$IMAGE" "$INSTALLER" "$APP"; do
    (( ++index ))
    codesign -d --extract-certificates="$certdir/item-$index-" "$signed"
    [[ -s "$certdir/item-$index-0" ]]
    if [[ $index -gt 1 ]]; then
      cmp -s "$certdir/item-1-0" "$certdir/item-$index-0"
    fi
  done
  "$DIR/audit-distribution.py" "$certdir"
  [[ "$(plutil -extract TaboraLegacyLeaf raw -o - "$INFO")" == "$(plutil -extract CertificateSHA1 raw -o - "$DIR/../Config/OfficialSigning.plist")" ]]
  [[ "$(plutil -extract TaboraTeam raw -o - "$INFO")" == "$TABORA_TEAM_ID" ]]
  [[ "$(plutil -extract TaboraSourceRevision raw -o - "$APP/Contents/Info.plist")" == "$(git -C "$DIR/.." rev-parse HEAD)" ]]
  "$DIR/verify-official.sh" "$APP"
  if [[ "$MODE" == official ]]; then
    spctl -a -t exec "$INSTALLER"
    spctl -a -t exec "$APP"
  fi
fi

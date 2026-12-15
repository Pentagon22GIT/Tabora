#!/bin/zsh
set -euo pipefail
readonly DIR="${0:A:h}" INSTALLER="$1" IMAGE="$2" MODE="$3"
[[ -d "$INSTALLER" && ! -e "$IMAGE" && ! -L "$IMAGE" && "$IMAGE" == *.dmg ]]
readonly ID=$(plutil -extract CFBundleIdentifier raw -o - "$INSTALLER/Contents/Info.plist")
if [[ "$MODE" == official ]]; then
  [[ "$ID" == dev.pent.Tabora.installer ]]
  source "$DIR/developer-id.zsh"
  CERT=$(tabora_signing_identity)
  tabora_verify_id "$INSTALLER" "$ID"
  "$DIR/verify-official.sh" "$INSTALLER/Contents/SharedSupport/Tabora.app"
else
  [[ "$MODE" == preview && "$ID" == dev.pent.Tabora.preview.installer ]]
fi
codesign --verify --deep --strict "$INSTALLER"
"$DIR/audit-distribution.py" "$INSTALLER"
stage=$(mktemp -d "${IMAGE:h}/image.XXXXXX")
umask 022
chmod 755 "$stage"
ditto "$INSTALLER" "$stage/Tabora Installer.app"
cp "$INSTALLER/Contents/Resources/Tabora.icns" "$stage/.VolumeIcon.icns"
/usr/bin/SetFile -a C "$stage"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "Tabora $(/bin/cat "$DIR/../VERSION")" -srcfolder "$stage" "$IMAGE"
if [[ "$MODE" == official ]]; then
  codesign --timestamp -s "$CERT" -i dev.pent.Tabora.dmg "$IMAGE"
  tabora_verify_id "$IMAGE" dev.pent.Tabora.dmg
fi

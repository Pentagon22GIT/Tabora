#!/bin/zsh
set -euo pipefail
readonly ROOT="${0:A:h:h}"
readonly APP="$1" BIN="$2" EDITION="$3"
readonly INSTALLER="${APP:h}/Tabora Installer.app"
readonly INFO="$INSTALLER/Contents/Info.plist"
[[ ! -e "$INSTALLER" && ! -L "$INSTALLER" && -x "$BIN" ]]
readonly LEGACY=$(plutil -extract CertificateSHA1 raw -o - "$ROOT/Config/OfficialSigning.plist")
[[ "$LEGACY" =~ '^[0-9A-F]{40}$' ]]
if [[ "$EDITION" == official ]]; then
  source "$ROOT/Scripts/developer-id.zsh"
  CERT=$(tabora_signing_identity)
  readonly ID="dev.pent.Tabora.installer"
  "$ROOT/Scripts/verify-official.sh" "$APP"
elif [[ "$EDITION" == preview ]]; then
  readonly ID="dev.pent.Tabora.preview.installer"
else
  exit 1
fi
mkdir -p "$INSTALLER/Contents/"{MacOS,Resources,SharedSupport}
/usr/bin/xcrun strip -S -o "$INSTALLER/Contents/MacOS/TaboraInstaller" "$BIN"
"$ROOT/Scripts/audit-distribution.py" "$INSTALLER/Contents/MacOS/TaboraInstaller"
cp -R "$APP/Contents/Resources/" "$INSTALLER/Contents/Resources/"
ditto "$APP" "$INSTALLER/Contents/SharedSupport/Tabora.app"
plutil -create xml1 "$INFO"
plutil -insert CFBundleIdentifier -string "$ID" "$INFO"
plutil -insert CFBundleExecutable -string TaboraInstaller "$INFO"
plutil -insert CFBundlePackageType -string APPL "$INFO"
plutil -insert CFBundleName -string 'Tabora Installer' "$INFO"
plutil -insert CFBundleIconFile -string Tabora.icns "$INFO"
plutil -insert CFBundleVersion -string "$(/bin/cat "$ROOT/BUILD_NUMBER")" "$INFO"
plutil -insert CFBundleShortVersionString -string "$(/bin/cat "$ROOT/VERSION")" "$INFO"
plutil -insert CFBundleDevelopmentRegion -string ja "$INFO"
plutil -insert CFBundleLocalizations -json '["ja","en","ko","zh-Hans","zh-Hant"]' "$INFO"
plutil -insert LSMinimumSystemVersion -string 13.0 "$INFO"
plutil -insert TaboraLegacyLeaf -string "$LEGACY" "$INFO"
if [[ "$EDITION" == official ]]; then
  plutil -insert TaboraTeam -string "$TABORA_TEAM_ID" "$INFO"
  codesign --force --options runtime --timestamp --sign "$CERT" "$INSTALLER"
  tabora_verify_id "$INSTALLER" "$ID"
else
  codesign --force --options runtime --timestamp=none --sign - "$INSTALLER"
fi
codesign --verify --deep --strict "$INSTALLER"

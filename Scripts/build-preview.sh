#!/bin/zsh
set -euo pipefail
readonly DIR="${0:A:h}" ROOT="${0:A:h:h}"
[[ ! -L "$ROOT/build" ]]
mkdir -p "$ROOT/build"
work=$(mktemp -d "$ROOT/build/local-preview.XXXXXX")
TABORA_BUILD_OUTPUT_DIR="$work/output" "$DIR/build-app.sh" preview
installer="$work/output/Tabora Installer.app"
image="$work/Tabora-$(cat "$ROOT/VERSION")-preview.dmg"
"$installer/Contents/MacOS/TaboraInstaller" --check-preview
"$DIR/create-dmg.sh" "$installer" "$image" preview
"$DIR/verify-dmg.sh" "$image" preview
print -r -- "$image"

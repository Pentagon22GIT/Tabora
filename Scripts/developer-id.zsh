#!/bin/zsh
# Source only from the official distribution scripts. Never echo account names.
tabora_signing_identity() {
  emulate -L zsh
  setopt pipefail
  [[ "${TABORA_TEAM_ID:-}" =~ '^[A-Z0-9]{10}$' ]] || {
    print -u2 'Developer IDのTeam IDをTABORA_TEAM_IDに指定してください。'; return 1
  }
  local matches
  matches=$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk -v team="$TABORA_TEAM_ID" '
    /"Developer ID Application: / && index($0, "(" team ")\"") && length($2)==40 {print $2}') || return 1
  if [[ -n "${TABORA_CERT_SHA1:-}" ]]; then
    matches=$(print -r -- "$matches" | /usr/bin/awk -v leaf="$TABORA_CERT_SHA1" '$0==leaf')
  fi
  [[ "$matches" =~ '^[A-F0-9]{40}$' ]] || {
    print -u2 '利用可能なDeveloper ID Applicationが1件に確定できません。複数ある場合はTABORA_CERT_SHA1で選択します。'; return 1
  }
  print -r -- "$matches"
}

tabora_verify_id() {
  local item=$1 identity=$2 details
  [[ "${TABORA_TEAM_ID:-}" =~ '^[A-Z0-9]{10}$' ]] || return 1
  /usr/bin/codesign --verify --strict --all-architectures -R="identifier \"$identity\" and anchor apple generic and certificate leaf[subject.OU] = \"$TABORA_TEAM_ID\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$item" || return 1
  details=$(/usr/bin/codesign -dvvv "$item" 2>&1) || return 1
  [[ "$details" == *Timestamp=* ]] || return 1
  [[ "$item" == *.dmg || "$details" == *runtime* ]] || return 1
}

if [[ "$ZSH_EVAL_CONTEXT" == toplevel ]]; then
  set -eu
  tabora_signing_identity >/dev/null || exit 1
  [[ "${TABORA_NOTARY_PROFILE:-}" =~ '^[a-zA-Z0-9._-]+$' ]] || { print -u2 'TABORA_NOTARY_PROFILEが必要です。'; exit 1; }
  /usr/bin/xcrun --find notarytool >/dev/null
  /usr/bin/xcrun --find stapler >/dev/null
fi

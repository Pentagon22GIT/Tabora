#!/bin/zsh
# Keep the original submitted bytes immutable. A lost receipt is not permission to resubmit.
set -euo pipefail
readonly DIR="${0:A:h}" IMAGE="${1:A}" RESULT="$2"
readonly WORK="${IMAGE:h}"
readonly PROFILE="${TABORA_NOTARY_PROFILE:?Missing Keychain profile name}"
readonly HASH=$(shasum -a 256 "$IMAGE" | awk '{print $1}')
[[ "$HASH" =~ '^[a-f0-9]{64}$' && ! -e "$RESULT" ]]
"$DIR/verify-dmg.sh" "$IMAGE" pending
if [[ ! -e "$WORK/submitted.sha256" ]]; then
  (set -C; print -r -- "$HASH" > "$WORK/submitted.sha256")
  xcrun notarytool submit "$IMAGE" -p "$PROFILE" --no-wait -f json > "$WORK/receipt.json" || {
    print -u2 '申請結果を確認できません。再申請せず、Apple側の履歴と照合してください。'; exit 1
  }
fi
[[ "$(/bin/cat "$WORK/submitted.sha256")" == "$HASH" ]]
ticket=$(plutil -extract id raw -o - "$WORK/receipt.json") || exit 1
[[ "$ticket" =~ '^[a-fA-F0-9-]{36}$' ]]
xcrun notarytool wait "$ticket" -p "$PROFILE" --timeout 20m -f json > "$WORK/status-$$.json" || {
  print -u2 '公証の完了を確認できません。復帰時は同じ申請を照会します。'; exit 1
}
[[ "$(plutil -extract status raw -o - "$WORK/status-$$.json")" == Accepted ]] || {
  xcrun notarytool log "$ticket" -p "$PROFILE" "$WORK/issues-$$.json" || true
  print -u2 '公証が承認されていません。ローカルの公証結果を確認してください。'; exit 1
}
cp -p "$IMAGE" "$RESULT"
xcrun stapler staple "$RESULT"
"$DIR/verify-dmg.sh" "$RESULT" official

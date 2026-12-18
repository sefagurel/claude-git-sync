#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IDENTITY="${SIGN_IDENTITY:-}"
PROFILE="${NOTARY_PROFILE:-}"
if [ -n "${NOTARY_KEY_PATH:-}" ]; then
  AUTH=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?NOTARY_KEY_ID is missing}" --issuer "${NOTARY_ISSUER:?NOTARY_ISSUER is missing}")
elif [ -n "$PROFILE" ]; then
  AUTH=(--keychain-profile "$PROFILE")
else
  AUTH=()
fi
if [ -z "$IDENTITY" ] || [ ${#AUTH} -eq 0 ]; then
  echo "Usage: SIGN_IDENTITY='Developer ID Application: Name (TEAMID)' NOTARY_PROFILE=<notarytool keychain profile> scripts/notarize.sh [output.dmg]" >&2
  echo "   or: SIGN_IDENTITY=… NOTARY_KEY_PATH=AuthKey.p8 NOTARY_KEY_ID=… NOTARY_ISSUER=… scripts/notarize.sh [output.dmg]" >&2
  exit 2
fi
APP="$ROOT/build/Claude Git Sync.app"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Resources/Info.plist")"
OUT="${1:-$ROOT/build/Claude-Git-Sync-$VERSION.dmg}"
[ -d "$APP" ] || "$ROOT/build.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/claude-git-sync-notarize.XXXXXX")"
MOUNT="$WORK/mount"
trap 'hdiutil detach -quiet "$MOUNT" 2>/dev/null || true; rm -rf "${WORK:?}"' EXIT
STAGE="$WORK/stage"
SIGNED="$STAGE/Claude Git Sync.app"
mkdir -p "$STAGE" "$MOUNT"
ditto "$APP" "$SIGNED"
ln -s /Applications "$STAGE/Applications"

field() {
  plutil -extract "$1" raw -o - - 2>/dev/null <<< "$2" || true
}

notarize() {
  local file="$1" reply="" id="" state="" tries=0 attempt
  for attempt in 1 2 3; do
    reply="$(xcrun notarytool submit "$file" "${AUTH[@]}" --output-format json 2>&1)" || true
    id="$(field id "$reply")"
    if [ -n "$id" ]; then
      break
    fi
    echo "Upload failed (attempt $attempt): $(echo "$reply" | tail -1)" >&2
    if [ $attempt -lt 3 ]; then
      sleep $((attempt * 20))
    fi
  done
  [ -n "$id" ] || { echo "Could not submit $(basename "$file") for notarization" >&2; exit 1; }
  echo "Submitted $(basename "$file"): $id"
  while true; do
    reply="$(xcrun notarytool info "$id" "${AUTH[@]}" --output-format json 2>&1)" || true
    state="$(field status "$reply")"
    case "$state" in
      Accepted)
        echo "Accepted"
        return 0 ;;
      Invalid|Rejected)
        echo "Notarization $state for $(basename "$file"):" >&2
        xcrun notarytool log "$id" "${AUTH[@]}" >&2 || true
        exit 1 ;;
      "")
        echo "Couldn't read the status, retrying: $(echo "$reply" | tail -1)" >&2 ;;
    esac
    tries=$((tries + 1))
    if [ $tries -ge 360 ]; then
      echo "Notarization didn't finish in two hours. Check it later: xcrun notarytool info $id --keychain-profile $PROFILE" >&2
      exit 1
    fi
    sleep 20
  done
}

package() {
  hdiutil create -quiet -volname "Claude Git Sync" -srcfolder "$STAGE" -format UDZO -ov "$OUT"
  codesign --force --timestamp --sign "$IDENTITY" "$OUT"
}

echo "Signing…"
if [ -f "$SIGNED/Contents/MacOS/cc-same" ]; then
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SIGNED/Contents/MacOS/cc-same"
fi
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SIGNED"
codesign --verify --strict --deep --verbose=1 "$SIGNED"

echo "Notarizing the DMG…"
package
notarize "$OUT"
xcrun stapler staple -q "$SIGNED"

echo "Rebuilding the DMG with the stapled app…"
package
notarize "$OUT"
xcrun stapler staple -q "$OUT"

spctl --assess --type open --context context:primary-signature --verbose=1 "$OUT"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$MOUNT" "$OUT"
spctl --assess --type execute --verbose=1 "$MOUNT/Claude Git Sync.app"
xcrun stapler validate -q "$MOUNT/Claude Git Sync.app"
hdiutil detach -quiet "$MOUNT"
echo "Ready: $OUT"

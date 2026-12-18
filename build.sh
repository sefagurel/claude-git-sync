#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP_NAME="Claude Git Sync"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/claude-git-sync.XXXXXX")"
trap 'rm -rf "${STAGE:?}"' EXIT

SOURCES=("$ROOT"/Sources/*.swift)
echo "Derleniyor (arm64 ve x86_64 aynı anda)…"
JOBS=()
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -parse-as-library -O -wmo -num-threads "$(sysctl -n hw.ncpu)" \
    -target "$arch-apple-macos26.0" \
    -module-name ClaudeGitSync \
    -framework AppKit -framework SwiftUI \
    "${SOURCES[@]}" -o "$STAGE/bin-$arch" &
  JOBS+=($!)
done
for job in $JOBS; do
  wait $job
done

APP="$STAGE/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$STAGE/bin-arm64" "$STAGE/bin-x86_64" -output "$APP/Contents/MacOS/ClaudeGitSync"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/ThirdPartyNotices.txt" "$APP/Contents/Resources/ThirdPartyNotices.txt"

if [ -n "${CC_SAME:-}" ]; then
  ENGINE="$CC_SAME"
  [ -x "$ENGINE" ] || { echo "CC_SAME does not point to an executable: $ENGINE" >&2; exit 1; }
elif [ -x "$BUILD/engine/cc-same" ]; then
  ENGINE="$BUILD/engine/cc-same"
else
  ENGINE="/Applications/Claude Session Sync.app/Contents/MacOS/cc-same"
fi
if [ -x "$ENGINE" ]; then
  install -m 755 "$ENGINE" "$APP/Contents/MacOS/cc-same"
else
  echo "Uyarı: hesap geçişi motoru (cc-same) bulunamadı; uygulama onu Claude Session Sync'in içinde arayacak." >&2
fi

echo "Simge hazırlanıyor…"
"$STAGE/bin-$(uname -m)" --cli icon "$STAGE/icon.png" >/dev/null
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" "128 128x128" "256 128x128@2x" \
            "256 256x256" "512 256x256@2x" "512 512x512" "1024 512x512@2x"; do
  size="${spec%% *}"
  name="${spec#* }"
  sips -s format png -z "$size" "$size" "$STAGE/icon.png" --out "$ICONSET/icon_$name.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --deep --sign - "$APP" >/dev/null

mkdir -p "$BUILD"
rm -rf "${BUILD:?}/$APP_NAME.app"
mv "$APP" "$BUILD/"
echo "Hazır: $BUILD/$APP_NAME.app"

#!/bin/bash
# Builds "Wi-Fi Kullanımı.app" into ./build. Pass --install to copy it to
# ~/Applications and (re)launch it.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Wi-Fi Kullanımı"
APP="build/$APP_NAME.app"

macos_major=$(sw_vers -productVersion | cut -d. -f1)
if [ "$macos_major" -lt 14 ]; then
  echo "Hata: macOS 14 (Sonoma) veya daha yenisi gerekiyor; bu Mac'te $(sw_vers -productVersion) var." >&2
  exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Hata: Swift derleyicisi bulunamadı. Xcode Komut Satırı Araçlarını kurun:" >&2
  echo "    xcode-select --install" >&2
  echo "Açılan pencerede 'Yükle'ye basın, kurulum bitince bu betiği yeniden çalıştırın." >&2
  exit 1
fi

mkdir -p build
if [ ! -f build/AppIcon.icns ]; then
  swiftc -O -o build/make-icon scripts/make-icon.swift
  build/make-icon build/AppIcon.iconset
  iconutil -c icns -o build/AppIcon.icns build/AppIcon.iconset
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  -o "$APP/Contents/MacOS/WiFiKullanim" Sources/*.swift
cp Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# An ad-hoc signature's identity is the hash of this exact build, so macOS would
# forget the Location permission after every rebuild. Name the bundle id as the
# identity instead, so permissions carry over to new builds.
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" Info.plist)
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
echo "Derlendi: $APP"

if [ "${1:-}" = "--install" ]; then
  # Quit a running copy first; it saves its data on the way out.
  if pkill -x WiFiKullanim 2>/dev/null; then
    for _ in $(seq 20); do pgrep -x WiFiKullanim >/dev/null || break; sleep 0.25; done
  fi
  # The main Applications folder; an account without admin rights can't write
  # there, so it falls back to the one in the home folder.
  DEST=/Applications
  if [ ! -w "$DEST" ]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
  fi
  rm -rf "$DEST/$APP_NAME.app"
  cp -R "$APP" "$DEST/"
  # Keep a single copy of the app on the Mac; Spotlight would list both.
  rm -rf "$APP"
  open "$DEST/$APP_NAME.app"
  echo "Kuruldu ve açıldı: $DEST/$APP_NAME.app"
  if [ "$DEST" = /Applications ] && [ -d "$HOME/Applications/$APP_NAME.app" ]; then
    echo "Not: eski bir kopya ~/Applications içinde duruyor; çöpe atabilirsiniz."
  fi
fi

#!/bin/zsh
# NetRadar.app összeállítása: release build + Info.plist + gyártói adatbázis + ad-hoc aláírás
set -e
cd "$(dirname "$0")"

# Univerzális bináris (Apple Silicon + Intel); ha nem megy, csak a saját architektúrára
if swift build -c release --arch arm64 --arch x86_64; then
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/NetRadar"
else
  swift build -c release
  BIN=.build/release/NetRadar
fi
APP="NetRadar.app"
# verzió: VERSION=1.2 ./build.sh (alapból a legutóbbi git címke); a build-szám a git commitok száma
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-1.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NetRadar"
strip -x "$APP/Contents/MacOS/NetRadar" 2>/dev/null || true

# IEEE MAC-gyártó lista (nyilvános fájl) – egyszer letöltjük és a csomagba tesszük
if [ ! -s Resources/oui.csv ]; then
  mkdir -p Resources
  echo "Gyártói adatbázis letöltése…"
  curl -fsSL --retry 2 -o Resources/oui.csv https://standards-oui.ieee.org/oui/oui.csv || echo "Figyelem: oui.csv letöltése nem sikerült, gyártók nélkül épül."
fi
[ -s Resources/oui.csv ] && cp Resources/oui.csv "$APP/Contents/Resources/"

# nyelvek (a rendszer saját szövegeihez és az engedélykérő ablakhoz)
for l in en hu; do mkdir -p "$APP/Contents/Resources/$l.lproj"; cp Resources/$l.lproj/InfoPlist.strings "$APP/Contents/Resources/$l.lproj/"; done

# alkalmazásikon (forrás: Icon/make_icon.swift → icon_1024.png → NetRadar.icns)
[ -s Icon/NetRadar.icns ] && cp Icon/NetRadar.icns "$APP/Contents/Resources/NetRadar.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>NetRadar</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>hu</string></array>
  <key>CFBundleDisplayName</key><string>NetRadar</string>
  <key>CFBundleIdentifier</key><string>local.netradar.app</string>
  <key>CFBundleExecutable</key><string>NetRadar</string>
  <key>CFBundleIconFile</key><string>NetRadar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSLocationUsageDescription</key><string>macOS only reveals the names of nearby Wi-Fi networks to apps with Location access. NetRadar uses them for the channel recommendation; your location is never read or stored.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>macOS only reveals the names of nearby Wi-Fi networks to apps with Location access. NetRadar uses them for the channel recommendation; your location is never read or stored.</string>
  <key>NSLocalNetworkUsageDescription</key><string>NetRadar uses the network to discover devices on your local network.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Kész: $(pwd)/$APP"

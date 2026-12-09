#!/bin/zsh
# NetRadar.app összeállítása: release build + Info.plist + gyártói adatbázis + ad-hoc aláírás
set -e
cd "$(dirname "$0")"

swift build -c release
APP="NetRadar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NetRadar "$APP/Contents/MacOS/NetRadar"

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
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSLocalNetworkUsageDescription</key><string>A NetRadar a helyi hálózaton lévő eszközök felderítéséhez használja a hálózatot.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Kész: $(pwd)/$APP"

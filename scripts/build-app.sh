#!/bin/zsh
# Builds build/House Cut.app (Apple silicon). --install copies it to /Applications.
set -euo pipefail
cd "${0:A:h}/.."; . scripts/env.sh
APP="build/House Cut.app"; VERSION=$(cat VERSION); BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
swift build -c release --product HouseCut
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/HouseCut "$APP/Contents/MacOS/HouseCut"; strip -S -x "$APP/Contents/MacOS/HouseCut"   # no symbols or build paths in what we ship
if [[ ! -f build/AppIcon.icns || docs/logo/icon.svg -nt build/AppIcon.icns ]]; then
  [[ -x build/render-svg ]] || swiftc -O scripts/render-svg.swift -o build/render-svg
  SET=build/AppIcon.iconset; rm -rf "$SET"; mkdir -p "$SET"
  for s in 16 32 128 256 512; do build/render-svg docs/logo/icon.svg "$SET/icon_${s}x${s}.png" $s; build/render-svg docs/logo/icon.svg "$SET/icon_${s}x${s}@2x.png" $((s*2)); done
  iconutil -c icns "$SET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"; cp Vendor/lame/LICENSE "$APP/Contents/Resources/LAME-LICENSE.txt"; cp Vendor/lame/COPYING "$APP/Contents/Resources/LAME-COPYING.txt"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>House Cut</string>
  <key>CFBundleDisplayName</key><string>House Cut</string>
  <key>CFBundleIdentifier</key><string>org.housecut.HouseCut</string>
  <key>CFBundleExecutable</key><string>HouseCut</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MP3 export uses LAME (lame.sourceforge.io), under the LGPL.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>House Cut transcribes speech in your media on this Mac so you can edit it as text.</string>
  <key>CFBundleDocumentTypes</key><array>
    <dict><key>CFBundleTypeName</key><string>House Cut Project</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Owner</string><key>LSItemContentTypes</key><array><string>org.housecut.project</string></array></dict>
    <dict><key>CFBundleTypeName</key><string>Media</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>None</string><key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string><string>public.image</string><string>public.folder</string></array></dict>
  </array>
  <key>UTExportedTypeDeclarations</key><array><dict><key>UTTypeIdentifier</key><string>org.housecut.project</string><key>UTTypeDescription</key><string>House Cut Project</string><key>UTTypeConformsTo</key><array><string>public.data</string></array><key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>housecut</string></array></dict></dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP"; echo "Built $APP $VERSION"
if [[ " $* " == *" --install "* ]]; then rm -rf "/Applications/House Cut.app"; cp -R "$APP" /Applications/; fi

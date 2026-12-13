#!/bin/bash
# Builds a universal (arm64 + x86_64) FileOrganizer.app, signs it ad-hoc, and packages zip + dmg.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.4.1}"
# The .app bundle is assembled and signed in DIST. On exFAT (the project disk) macOS adds ._* files inside the bundle and
# codesign refuses it, so set DIST to a temporary folder on the system disk (e.g. DIST=/private/tmp/fo-dist) and copy the zip/dmg back.
DIST="${DIST:-dist}"; APP="$DIST/FileOrganizer.app"
rm -rf "$DIST"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# guard: the author's welcome message must never be lost by an automated edit
for phrase in "شغلكم وتعبكم يستاهل الاهتمام، وعشان كذا سويت لكم FO" "يشتغل بدون إنترنت، وملفاتكم تبقى عندكم ولا ينرفع منها شيء" "الله يوفّقكم، ومن نجاح لنجاح" "يحيى العيدروس"; do
  grep -q "$phrase" Sources/FileOrganizer/SmartAssistant.swift || { echo "✗ welcome text missing: $phrase"; exit 1; }
done

echo "▸ building universal release…"
swift build -c release --arch arm64 --arch x86_64 --product FileOrganizer
swift build -c release --arch arm64 --arch x86_64 --product fo
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
cp "$BIN/FileOrganizer" "$APP/Contents/MacOS/FileOrganizer"
cp "$BIN/fo" "$DIST/fo"

echo "▸ accent colour (asset catalog)…"
xcrun actool scripts/Assets.xcassets --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 13.0 \
  --accent-color AccentColor --output-partial-info-plist "$DIST/assets-partial.plist" --output-format human-readable-text >/dev/null
rm -f "$DIST/assets-partial.plist"

# developer signature shown in the welcome window (optional: put a transparent PNG at scripts/Resources/signature.png)
[ -f scripts/Resources/signature.png ] && cp scripts/Resources/signature.png "$APP/Contents/Resources/signature.png"

echo "▸ icon…"
mkdir -p "$DIST/icon.iconset"
swift scripts/make_icon.swift "$DIST/icon-1024.png"
for s in 16 32 64 128 256 512; do
  sips -z $s $s "$DIST/icon-1024.png" --out "$DIST/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$DIST/icon-1024.png" --out "$DIST/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$DIST/icon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$DIST/icon.iconset" "$DIST/icon-1024.png"

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>FileOrganizer</string>
  <key>CFBundleDisplayName</key><string>FileOrganizer</string>
  <key>CFBundleIdentifier</key><string>com.fileorganizer.app</string>
  <key>CFBundleExecutable</key><string>FileOrganizer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSAccentColorName</key><string>AccentColor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>ar</string>
  <key>CFBundleLocalizations</key><array><string>ar</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSRemovableVolumesUsageDescription</key><string>يحتاج التطبيق إلى قراءة مجلدات المشروع على الأقراص الخارجية لفرزها.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>يحتاج التطبيق إلى قراءة مجلدات المشروع لفرزها.</string>
  <key>NSDesktopFolderUsageDescription</key><string>يحتاج التطبيق إلى قراءة مجلدات المشروع لفرزها.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>يحتاج التطبيق إلى قراءة مجلدات المشروع لفرزها.</string>
  <key>NSAppleEventsUsageDescription</key><string>يقرأ البرنامج محتوى سلة المحذوفات عبر Finder لكشف الملفات العالقة على الأقراص الخارجية. لا يحذف شيئاً.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>يحتاج التطبيق إلى قراءة مجلدات المشروع على الشبكة لفرزها.</string>
</dict></plist>
PL

echo "▸ signing (ad-hoc)…"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" && echo "signature ok"
lipo -info "$APP/Contents/MacOS/FileOrganizer"

echo "▸ packaging…"
cat > "$DIST/Install.command" <<'IN'
#!/bin/bash
# Copies the app to /Applications and removes the download quarantine flag so it opens on this Mac.
cd "$(dirname "$0")"
rm -rf "/Applications/FileOrganizer.app"
cp -R "FileOrganizer.app" "/Applications/"
xattr -cr "/Applications/FileOrganizer.app"
open "/Applications/FileOrganizer.app"
IN
chmod +x "$DIST/Install.command"
cp README-AR.md "$DIST/README-AR.md" 2>/dev/null || true
(cd "$DIST" && ditto -c -k --norsrc --noextattr --keepParent FileOrganizer.app "FileOrganizer-$VERSION.zip")
STAGE="$(mktemp -d)"; cp -R "$APP" "$STAGE/"; cp "$DIST/Install.command" "$STAGE/"; cp README-AR.md "$STAGE/" 2>/dev/null || true
hdiutil create -quiet -volname "FileOrganizer" -srcfolder "$STAGE" -ov -format UDZO "$DIST/FileOrganizer-$VERSION.dmg"
rm -rf "$STAGE"
ls -lh "$DIST"

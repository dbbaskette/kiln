#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"

export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/private/tmp}/tart-library-module-cache"
export CLANG_MODULE_CACHE_PATH="$SWIFTPM_MODULECACHE_OVERRIDE"
swift build --disable-sandbox --scratch-path .build -c release
bin_dir="$(swift build --disable-sandbox --scratch-path .build -c release --show-bin-path)"

app_dir="$project_dir/dist/Tart Library.app"
mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"
cp "$bin_dir/TartLibrary" "$app_dir/Contents/MacOS/TartLibrary"
cp "$bin_dir/TartRegistryRelay" "$app_dir/Contents/MacOS/TartRegistryRelay"
cp Resources/TartMascot.png "$app_dir/Contents/Resources/TartMascot.png"
./scripts/build-icon.sh Resources/TartMascot.png "$app_dir/Contents/Resources/AppIcon.icns"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>TartLibrary</string>
  <key>CFBundleIdentifier</key><string>dev.local.tartlibrary</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Tart Library</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.0</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Tart Library connects to its local OCI registry for VM images.</string>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app_dir"
echo "$app_dir"

#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"

if (( $# > 1 )) || [[ -n "${1:-}" && "${1:-}" != --stage-for-package ]]; then
    echo "Usage: ./scripts/build-app.sh [--stage-for-package]" >&2
    exit 2
fi

export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/private/tmp}/kiln-module-cache"
export CLANG_MODULE_CACHE_PATH="$SWIFTPM_MODULECACHE_OVERRIDE"
swift build --disable-sandbox --scratch-path .build -c release
swift build --package-path ContainerEngine --disable-sandbox -c release --only-use-versions-from-resolved-file
engine_bin="$(swift build --package-path ContainerEngine -c release --show-bin-path)"
bin_dir="$(swift build --disable-sandbox --scratch-path .build -c release --show-bin-path)"

app_dir="$project_dir/dist/Kiln.app"
mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"
# Do not ship obsolete executables when refreshing an older staging directory.
rm -f "$app_dir/Contents/MacOS/TartContainers" "$app_dir/Contents/MacOS/TartRegistryRelay" \
    "$app_dir/Contents/Resources/CI/tart-test-vm.sh"
mkdir -p "$app_dir/Contents/Resources/Maps"
cp Resources/Maps/* "$app_dir/Contents/Resources/Maps/"
cp docs/getting-started.md "$app_dir/Contents/Resources/"
cp "$bin_dir/Kiln" "$app_dir/Contents/MacOS/Kiln"
cp "$bin_dir/KilnMCPKey" "$app_dir/Contents/MacOS/KilnMCPKey"
cp "$bin_dir/KilnRegistryRelay" "$app_dir/Contents/MacOS/KilnRegistryRelay"
bash scripts/container-resources.sh "$app_dir/Contents/Resources/Linux"
cp "$engine_bin/KilnContainers" "$app_dir/Contents/MacOS/KilnContainers"
ci_dir="$app_dir/Contents/Resources/CI"
mkdir -p "$ci_dir/Runner" "$ci_dir/Dashboard"
cp CI/dashboard.py "$ci_dir/"
cp CI/Dashboard/* "$ci_dir/Dashboard/"
cp CI/kiln-test-vm.sh CI/ubuntu_quick.py CI/storage.py CI/guest_storage.py CI/discovery.py CI/kit.py CI/compose.py CI/stacks.py CI/investigate.py CI/hub.py CI/lab.py CI/guest.py CI/guesthost.py CI/connect.sh CI/relay.sh CI/mcp_remote.py CI/kiln_ci.py CI/tart_ci.py CI/packages.py CI/cache_policy.py CI/shared.py CI/security.py CI/assist.py CI/verify.py CI/studio.py CI/network.py CI/workspace.py CI/chat.py CI/connect.py skills/command.md skills/verify.md "$ci_dir/"
cp CI/kiln CI/automation.py CI/builder.py CI/build_profiles.py CI/buildpacks.py CI/infra.py CI/cluster.py CI/kube_check.py CI/bridge.py CI/platforms.py CI/workflow.py CI/services.py CI/infra-guest.sh CI/builder_setup.py CI/builder-guest.sh CI/builder-setup.sh "$ci_dir/"
cp skills/kiln-scan/SKILL.md "$ci_dir/scan.md"
cp CI/insights.py CI/pipelines.py CI/failures.py CI/kube_access.py CI/kube_config.py CI/kube_containers.py "$ci_dir/"
cp skills/kiln/SKILL.md "$ci_dir/"
cp CI/Runner/*.py "$ci_dir/Runner/"
cp -R CI/Runner/profiles "$ci_dir/Runner/"
# Icon Composer provides layered appearances plus an .icns fallback for older macOS.
icon_build_dir="$(mktemp -d "${TMPDIR:-/private/tmp}/kiln-icon.XXXXXX")"
trap 'rm -rf "$icon_build_dir"' EXIT
(cd / && xcrun actool --compile "$icon_build_dir" --platform macosx \
  --minimum-deployment-target 13.0 --app-icon KilnIcon \
  --output-partial-info-plist "$icon_build_dir/icon-info.plist" "$project_dir/Resources/KilnIcon.icon")
cp "$icon_build_dir/Assets.car" "$icon_build_dir/KilnIcon.icns" "$app_dir/Contents/Resources/"
rm -f "$app_dir/Contents/Resources/AppIcon.icns"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Kiln</string>
  <key>CFBundleIdentifier</key><string>dev.local.tartlibrary</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDisplayName</key><string>Kiln</string>
  <key>CFBundleName</key><string>Kiln</string>
  <key>CFBundleIconFile</key><string>KilnIcon</string>
  <key>CFBundleIconName</key><string>KilnIcon</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>dev.local.tartlibrary.navigation</string>
    <key>CFBundleURLSchemes</key><array><string>kiln</string><string>tart-studio</string></array>
  </dict></array>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>4.0.0</string>
  <key>CFBundleVersion</key><string>58</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Kiln connects to local guests and can share selected ports and the optional read-only CI dashboard on your network.</string>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict></plist>
PLIST
if [[ "${1:-}" != --stage-for-package ]]; then
    bash scripts/sign-app.sh "${KILN_SIGN_IDENTITY:-auto}"
fi
echo "$app_dir"

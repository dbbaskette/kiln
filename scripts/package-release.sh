#!/bin/bash
# Build a clean Apple silicon release from a committed revision.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(uname -m)" = arm64 || { echo "Use an Apple silicon Mac." >&2; exit 1; }
revision=$(git rev-parse --verify "HEAD^{commit}")
git diff --quiet HEAD -- || { echo "Commit the release changes before packaging." >&2; exit 1; }
output="${KILN_RELEASE_DIR:-$PWD/dist}"
mkdir -p "$output"
output=$(cd "$output" && pwd)
work=$(mktemp -d /private/tmp/kiln-release.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export COPYFILE_DISABLE=1
git archive "$revision" | tar xf - -C "$work"
cd "$work"
./scripts/build-app.sh --stage-for-package
app="$work/dist/Kiln.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
name="Kiln-$version-arm64"
root="$work/payload"

# Include licenses and the pinned source revisions with both downloads.
resources="$app/Contents/Resources"
python3 - "$resources" "$revision" <<'PY'
from pathlib import Path
import json, sys
resources = Path(sys.argv[1])
notices = resources / "Notices"
notices.mkdir()
(notices / "Kiln.txt").write_text(
    "Kiln revision " + sys.argv[2] + "\nhttps://github.com/dbbaskette/kiln\n"
    "Linux 6.18.56 ARM64 from Kata Containers 4.3.1, kernel config 208.\n"
    "Linux source and Kata build inputs accompany this release on GitHub.\n"
    "Apple Containerization and vminit from apple/containerization 0.60.0.\n"
)
for pin in json.loads(Path("ContainerEngine/Package.resolved").read_text())["pins"]:
    name = pin["identity"]
    base = Path("ContainerEngine/.build/checkouts") / name
    files = sorted(p for p in base.rglob("*") if p.is_file()
                   and p.stem.lower() in ("license","notice","notices","copying")
                   and p.suffix.lower() in ("",".md",".txt") and ".git" not in p.parts)
    if not files:
        raise SystemExit("Missing license for " + name)
    with (notices / (name+".txt")).open("w") as out:
        print(pin["location"], pin["state"]["revision"], file=out)
        for f in files:
            print("\n", f.relative_to(base), "\n", f.read_text(), file=out)
PY
cp scripts/notices/*.txt "$resources/Notices/"
# The release path must never silently fall back to an ad hoc signature.
signing="${KILN_SIGN_IDENTITY:-development}"
if [[ "$signing" == auto ]]; then signing=development; fi
bash scripts/sign-app.sh "$signing"
if [[ "$signing" == - ]]; then
    signature="The app is ad hoc signed."
else
    signature="The app is signed with an Apple Development certificate."
fi
mkdir "$root"
mv "$app" "$root/Kiln.app"
app="$root/Kiln.app"
for binary in "$app"/Contents/MacOS/*; do lipo -verify_arch arm64 "$binary"; done
ditto -c -k --norsrc --keepParent "$app" "$name.zip"
pkgbuild --analyze --root "$root" components.plist
plutil -replace 0.BundleIsRelocatable -bool false components.plist
plutil -replace 0.BundleOverwriteAction -string upgrade components.plist
pkgbuild --root "$root" --component-plist components.plist --install-location /Applications \
    --identifier dev.kiln.pkg.app --version "$version" --ownership recommended Kiln.pkg
cat > Distribution.xml <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Kiln $version</title>
  <welcome file="welcome.html"/>
  <options customize="never" hostArchitectures="arm64" require-scripts="false"/>
  <volume-check><allowed-os-versions><os-version min="13.0"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="kiln"/></choices-outline>
  <choice id="kiln" visible="false" title="Kiln"><pkg-ref id="dev.kiln.pkg.app"/></choice>
  <pkg-ref id="dev.kiln.pkg.app" version="$version" onConclusion="none">Kiln.pkg</pkg-ref>
</installer-gui-script>
EOF
mkdir installer
cat > installer/welcome.html <<EOF
<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{font:14px -apple-system;line-height:1.45}h1{color:#c63f71;font-size:26px}</style></head>
<body><h1>Kiln $version</h1>
<p>Manage VMs, run containers, and test projects on your Mac.</p>
<p><b>Before installing</b> · Finish active jobs and quit Kiln, Tart Studio or Tart Library.</p>
<p>Installer puts Kiln.app in Applications. It replaces an existing Kiln.app and leaves your machines, projects and preferences in place.</p>
<p><b>Apple silicon</b> · macOS 13 or later. Containers and the managed registry require macOS 26 or later. Install Tart separately for Tart VMs.</p>
<p>$signature The installer is unsigned. Neither is notarized by Apple.</p></body></html>
EOF
productbuild --distribution Distribution.xml --resources installer --package-path . "$name.pkg"
pkgutil --expand-full "$name.pkg" extracted
ditto -x -k "$name.zip" unpacked
for copy in extracted/Kiln.pkg/Payload/Kiln.app unpacked/Kiln.app; do
    codesign --verify --deep --strict "$copy"
    diff -qr "$app" "$copy"
done
shasum -a 256 "$name.pkg" "$name.zip" > SHA256SUMS
mkdir -p "$output/$version"
cp "$name.pkg" "$name.zip" SHA256SUMS "$output/$version/"
echo "Release $version from $revision in $output/$version"

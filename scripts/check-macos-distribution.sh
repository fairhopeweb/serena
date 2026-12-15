#!/bin/bash
# Prepare a local macOS distribution including an upstream-signed executable.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
node=${1:-/usr/local/bin/node}
node="$(cd "$(dirname "$node")" && pwd)/$(basename "$node")"
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcrun --find actool >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun --find actool >/dev/null
team=HX7739G8FX
codesign --verify --strict "$node"
codesign -dv "$node" 2>&1 | grep -x "TeamIdentifier=$team" >/dev/null || {
  echo "Pass a macOS node binary signed by the Node.js Foundation" >&2
  exit 1
}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/serena-distribution.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p AppIcon.icon/Assets payload/nested
cp "$root/research/23-homepage/preview.png" "Install window.png"
cp "$root/research/23-homepage/mark.svg" AppIcon.icon/Assets/Mark.svg
cat >AppIcon.icon/icon.json <<'JSON'
{
  "fill-specializations": [{"value":{"solid":"srgb:0.12,0.13,0.14,1.0"}}],
  "groups":[{
    "name":"Mark", "layers":[{"name":"Serena","image-name":"Mark.svg","glass":true}],
    "lighting":"individual","specular":true,
    "shadow":{"kind":"neutral","opacity":0.45}
  }],
  "supported-platforms":{"squares":["macOS"]}
}
JSON
echo 'distribution probe' > payload/nested/check.txt
framework=Probe.framework
bundle=$framework/Versions/A
service=$bundle/XPCServices/Status.xpc
mkdir -p "$bundle/Resources" "$service/Contents/MacOS"
ln -s A "$framework/Versions/Current"
for part in Probe Resources XPCServices; do
  ln -s "Versions/Current/$part" "$framework/$part"
done
metadata() {
  cat >"$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>org.serena.proof.$2</string>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundlePackageType</key><string>$3</string>
</dict></plist>
PLIST
}
metadata "$bundle/Resources/Info.plist" Probe FMWK
metadata "$service/Contents/Info.plist" Status 'XPC!'
cat >runner.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>com.apple.security.network.client</key><true/>
</dict></plist>
PLIST
echo 'int probe(void) { return 42; }' > lib.c
echo 'extern int probe(void); int main(void) { return probe() != 42; }' > main.c
echo 'int main(void) { return 0; }' > runner.c
xcrun clang -dynamiclib lib.c -o "$bundle/Probe" -install_name "@rpath/$bundle/Probe"
xcrun clang -Wl,-headerpad_max_install_names -F. -framework Probe main.c -o Distribution
xcrun clang runner.c -o Runner
cp Runner "$service/Contents/MacOS/Status"
codesign --force -s - --entitlements runner.plist "$service"
codesign --force -s - "$framework"
codesign --verify --strict "$service"
codesign --verify --strict "$framework"
# Give the package a path containing spaces and keep a copy for byte comparison.
mkdir 'Upstream tools'
cp "$node" 'Upstream tools/node'
cat >serena.json <<'JSON'
{
  "name": "Distribution",
  "product": "Distribution",
  "bundleId": "org.serena.proof.Distribution",
  "version": "1.0.0", "build": "42",
  "minimumOSVersion": "27.0",
  "assetCatalog": "AppIcon.icon",
  "embeddedFrameworks": ["Probe.framework"],
  "helperBinaries": [
    {"source":"Runner","destination":"runner/bin/runner","entitlements":"runner.plist"},
    {"source":"Upstream tools/node","destination":"runner/bin/node",
     "preserveUpstreamSignature":{"expectedTeamID":"HX7739G8FX"}}
  ],
  "stagedResources": [{"source":"payload","destination":"fixtures"}],
  "infoPlistEntries": {
    "BuildChannel":"preview",
    "NSAppTransportSecurity":{"NSAllowsLocalNetworking":true}
  },
  "dmgLayout": {
    "backgroundImage":"Install window.png",
    "windowBounds":[120,120,600,360], "iconSize":96,
    "applicationPosition":[160,180], "applicationsPosition":[440,180]
  }
}
JSON
scratch=${SERENA_DISTRIBUTION_BUILD:-"$tmp/build"}
(
  cd "$root"
  swift build --scratch-path "$scratch" --product serena-cli
)
bin=$(cd "$root" && swift build --scratch-path "$scratch" --show-bin-path)
"$bin/serena-cli" package --product Distribution --package-path "$root" \
  --manifest "$tmp/serena.json" --binary "$tmp/Distribution" \
  --format dmg --sign ad-hoc --output "$tmp/Output"
verify_app() {
  local app=$1
  local resources="$app/Contents/Resources"
  local frameworks="$app/Contents/Frameworks"
  local runner="$resources/runner/bin"
  local info="$app/Contents/Info.plist"
  for component in "$app" "$frameworks/$framework" "$frameworks/$service" \
    "$app/Contents/MacOS/Distribution" "$runner/node" "$runner/runner"; do
    codesign --verify --strict --verbose=1 "$component"
  done
  codesign -dv "$runner/node" 2>&1 | grep -x "TeamIdentifier=$team" >/dev/null
  cmp "$node" "$runner/node"
  for helper in "$frameworks/$service" "$runner/runner"; do
    codesign -d --entitlements - "$helper" 2>/dev/null |
      grep 'com.apple.security.network.client' >/dev/null
  done
  test -s "$resources/Assets.car"
  test "$(plutil -extract CFBundleIconName raw "$info")" = AppIcon
  test "$(plutil -extract BuildChannel raw "$info")" = preview
  test "$(plutil -extract NSAppTransportSecurity.NSAllowsLocalNetworking raw "$info")" = true
  cmp payload/nested/check.txt "$resources/fixtures/nested/check.txt"
  otool -l "$app/Contents/MacOS/Distribution" | grep -F 'path @executable_path/../Frameworks'
  "$app/Contents/MacOS/Distribution"
}
verify_app "$tmp/Output/Distribution.app"
dmg="$tmp/Output/Distribution.dmg"
hdiutil verify "$dmg"
mkdir Mounted
hdiutil attach "$dmg" -readonly -nobrowse -mountpoint "$tmp/Mounted"
trap 'hdiutil detach "$tmp/Mounted" && rm -rf "$tmp"' EXIT
test "$(readlink Mounted/Applications)" = /Applications
test -n "$(find Mounted/.background -type f -name '*.png' -print -quit)"
test "$(dd if=Mounted/.DS_Store bs=1 skip=4 count=4 2>/dev/null)" = Bud1
verify_app "$tmp/Mounted/Distribution.app"
echo 'Verified application, disk image, resources, icon, framework, nested service and helpers'

#!/bin/zsh
# Build the signed tvOS Release and update Cargo on a paired Apple TV.
set -euo pipefail

if [[ $# != 1 ]]; then
  print -u2 "Usage: $0 <paired device name or ID>"
  exit 2
fi

device="$1"
cd "$(dirname "$0")/.."
# build-number.sh also writes Config/Version.xcconfig: the version from VERSION.
{ read -r build; read -r commit; } < <(./scripts/build-number.sh)
version="$(node Vendor/factory/version.mjs --json | sed -E 's/.*"version":"([^"]+)".*/\1/')"

# A local rebuild can have the same git count as the installed app.
apps="$(xcrun devicectl device info apps --device "$device" --bundle-id app.cargo.CargoTVOS --json-output -)"
installed="$(print -r -- "$apps" | jq -er '[.result.apps[].bundleVersion | split(".")[0] | tonumber] | max // 0')"
if (( build <= installed )); then build=$((installed + 1)); fi

xcodegen generate --quiet
./scripts/no-spotlight.sh build
derivedData=build/DerivedData-tvOS
xcodebuild build -project Cargo.xcodeproj -scheme CargoTVOS -configuration Release \
  -destination 'generic/platform=tvOS' -derivedDataPath "$derivedData" \
  -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
  CURRENT_PROJECT_VERSION="$build" CARGO_COMMIT="$commit" -quiet

app="$derivedData/Build/Products/Release-appletvos/Cargo.app"
xcrun devicectl device install app --device "$device" "$app"
print "Cargo $version ($build, $commit) installed on $device."

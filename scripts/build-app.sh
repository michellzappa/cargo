#!/bin/zsh
# Build Cargo.app and install it to ~/Applications by default, signed with the
# stable Apple Development identity from project.yml (so Keychain and TCC
# grants survive rebuilds). Use --system only when a /Applications install is
# explicitly wanted.
#
# The install quits Cargo, which stops every stream. The script first asks
# Cargo for its players and streams. When a screen plays, it asks (in a
# terminal) or refuses (with no terminal). --force skips the check. After the
# install it opens Cargo again and waits until `cargoctl status` answers.
#
#   ./scripts/build-app.sh            # Release → ~/Applications/Cargo.app
#   ./scripts/build-app.sh --debug
#   ./scripts/build-app.sh --system   # Release → /Applications/Cargo.app
#   ./scripts/build-app.sh --force    # Relaunch also while a screen plays
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
config=Release
installRoot="/Users/${USER}/Applications"
privilegedInstall=false
force=false
for argument in "$@"; do
  case "$argument" in
    --debug) config=Debug ;;
    --force) force=true ;;
    --system)
      installRoot=/Applications
      privilegedInstall=true
      ;;
    *) print -u2 "Unknown option: $argument"; exit 2 ;;
  esac
done

cd "$here"
target="$installRoot/Cargo.app"

# True while the resident runs. cargoctl and cargo-mcp run the same binary
# with --cli or --mcp, so match the bare launch only.
resident_running() { pgrep -f '/Contents/MacOS/Cargo$' >/dev/null; }

# Prints one line for each screen that plays or loads and each stream that
# sends bytes. Prints nothing when Cargo does not run or nothing plays.
active_playback() {
  resident_running || return 0
  local cli=()
  if [[ -x "$target/Contents/MacOS/Cargo" ]]; then
    cli=("$target/Contents/MacOS/Cargo" --cli)
  elif [[ -x "$HOME/.local/bin/cargoctl" ]]; then
    cli=("$HOME/.local/bin/cargoctl")
  else
    return 0
  fi
  if ! command -v jq >/dev/null; then
    print "jq is missing, so the script cannot read Cargo's players."
    return 0
  fi
  "${cli[@]}" players 2>/dev/null \
    | jq -r '.[]? | select(.status == "playing" or .status == "loading") | "screen \(.screenName): \(.status) \(.title // "a video")"' 2>/dev/null || true
  "${cli[@]}" streams 2>/dev/null \
    | jq -r '.streams[]? | "stream to \(.info.client): \(.info.title)"' 2>/dev/null || true
}

# Refuses or asks when a screen plays. A yes sets force, so the second check
# before the quit does not ask again.
check_playback() {
  [[ "$force" == true ]] && return 0
  local playing
  playing="$(active_playback)"
  [[ -n "$playing" ]] || return 0
  print -u2 "Cargo streams now. The install quits Cargo and stops this playback:"
  print -r -- "$playing" | sed 's/^/  /' >&2
  if [[ -t 0 ]]; then
    local answer
    read -r "answer?Relaunch Cargo anyway? [y/N] "
    if [[ "$answer" == [yY]* ]]; then
      force=true
      return 0
    fi
  else
    print -u2 "Run again with --force to relaunch anyway."
  fi
  exit 1
}

check_playback
./scripts/no-spotlight.sh build
# build-number.sh also writes Config/Version.xcconfig (version and build).
{ read -r build; read -r commit; } < <(./scripts/build-number.sh)
xcodegen generate --quiet
xcodebuild -project Cargo.xcodeproj -scheme Cargo -configuration "$config" \
  -derivedDataPath build/DerivedData CURRENT_PROJECT_VERSION="$build" CARGO_COMMIT="$commit" \
  CODE_SIGNING_ALLOWED=NO -quiet build
app="build/DerivedData/Build/Products/$config/Cargo.app"
# Xcode's Debug product is an executable shim that loads Cargo.debug.dylib at
# launch. Sign nested code first, otherwise the outer app can carry a stable
# Team ID while dyld rejects the debug dylib's linker/adhoc signature.
# Two valid certificates can share the "Apple Development" name, and codesign
# refuses an ambiguous name. Sign by hash. Grants survive because the designated
# requirement names the certificate's common name, not its hash.
identity="${CARGO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2; exit }')}"
[[ -n "$identity" ]] || { print -u2 "No Apple Development signing identity found."; exit 1; }
setopt null_glob
# Sparkle ships signed by its own team; hardened runtime refuses to load
# a framework from another team, so sign it with ours first.
if [[ -d "$app/Contents/Frameworks/Sparkle.framework" ]]; then
  codesign --force --deep --options runtime --sign "$identity" "$app/Contents/Frameworks/Sparkle.framework"
fi
for nested in "$app/Contents/MacOS"/*.dylib "$app/Contents/Frameworks"/*.dylib; do
  [[ -e "$nested" ]] || continue
  codesign --force --sign "$identity" --options runtime "$nested"
done
# The build is unsigned, so Xcode did not expand the entitlements. Read the App Group from the built
# Info.plist (the CARGO_APP_GROUP setting of project.yml) and fill it in. Extensions first, then the app.
appGroup="$(/usr/libexec/PlistBuddy -c 'Print :CargoAppGroup' "$app/Contents/Info.plist")"
[[ -n "$appGroup" && "$appGroup" != *'$('* ]] || { print -u2 "The built app has no App Group."; exit 1; }
renderedEntitlements="$(mktemp -d)"
trap 'rm -rf -- "$renderedEntitlements"' EXIT
renderEntitlements() { sed "s|\$(CARGO_APP_GROUP)|$appGroup|g" "$1" > "$2"; }
for plugin in "$app/Contents/PlugIns"/*.appex; do
  [[ -e "$plugin" ]] || continue
  name="$(basename "$plugin" .appex)"
  renderEntitlements "Resources/$name.entitlements" "$renderedEntitlements/$name.entitlements"
  codesign --force --sign "$identity" --entitlements "$renderedEntitlements/$name.entitlements" --options runtime "$plugin"
done
renderEntitlements Resources/Cargo.entitlements "$renderedEntitlements/Cargo.entitlements"
codesign --force --sign "$identity" --entitlements "$renderedEntitlements/Cargo.entitlements" --options runtime "$app"

check_playback
if resident_running; then
  osascript -e 'tell application "Cargo" to quit' >/dev/null 2>&1 || true
  for _ in {1..20}; do resident_running || break; sleep 0.5; done
fi
if [[ "$privilegedInstall" == true ]]; then
  # This is intentionally the only privileged step: users who choose the
  # system-wide location authenticate once for the replacement, not at launch.
  sudo -v
  sudo rm -rf -- "$target"
  sudo /usr/bin/ditto "$app" "$target"
  sudo codesign --verify --strict "$target"
else
  mkdir -p "$installRoot"
  rm -rf -- "$target"
  /usr/bin/ditto "$app" "$target"
  codesign --verify --strict "$target"
fi
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$target/Contents/Info.plist")"
# Cargo's CLI and MCP server run inside the app binary so that they keep the app's Keychain grants.
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\nexec "%s/Contents/MacOS/Cargo" --cli "$@"\n' "$target" > "$HOME/.local/bin/cargoctl"
chmod +x "$HOME/.local/bin/cargoctl"
printf '#!/bin/sh\nexec "%s/Contents/MacOS/Cargo" --mcp\n' "$target" > "$HOME/.local/bin/cargo-mcp"
chmod +x "$HOME/.local/bin/cargo-mcp"
printf '%s (version %s, build %s, %s)\n' "$target" "$version" "$build" "$commit"

# Open the new build and wait until the resident answers.
open -g "$target"
for _ in {1..60}; do
  if "$target/Contents/MacOS/Cargo" --cli status >/dev/null 2>&1; then
    print "Cargo runs again and answers cargoctl status."
    exit 0
  fi
  sleep 1
done
print -u2 "Cargo did not answer cargoctl status within 60 s. Run cargoctl status to check."
exit 1

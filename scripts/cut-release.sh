#!/usr/bin/env bash
# The release cut (factory standards/versioning.md section 5). mz runs it.
# Agents never run it and never tag.
#
#   scripts/cut-release.sh                  next odometer step, ship it
#   scripts/cut-release.sh --version 1.0.0  a higher version that mz names
#   scripts/cut-release.sh --dry-run        say what would ship, change nothing
#   scripts/cut-release.sh --allow-red      ship a commit that is not green (emergency)
#
# Steps, in a throwaway worktree at origin/main:
#   0. Waiting updates in changelog/updates/: write VERSION, stamp the updates
#      (changelog.mjs --stamp), write the CHANGELOG.md section (the release
#      workflow and HouseKit's About pane read it), commit
#      "chore: release X.Y.Z" and push it to main.
#   1. Wait until the release commit is green (release.json requiredChecks).
#   2. Start .github/workflows/release.yml (the HouseKit Mac release): build,
#      Developer ID, notarize, GitHub Release, Sparkle appcast.
#
# Rerunnable: a release commit with no release ships on the next run. A
# finished release with no waiting updates stops with exit 0.
# Exit 3: a preflight check failed (gh login, Actions secrets). Nothing changed.
#
# Gaps from the standard, until housekit#9 lands: the Mac release workflow
# tags and publishes in one run, and the iPhone and Apple TV apps have no
# store upload yet.
set -euo pipefail

dry=0 allow_red=0 want=""
while (($#)); do
  case "$1" in
    --dry-run) dry=1 ;;
    --allow-red) allow_red=1 ;;
    --version) want="${2:?--version takes X.Y.Z}"; shift ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "cut-release: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

repo="$(git rev-parse --show-toplevel)"
cd "$repo"
say() { echo "cut-release: $*"; }
die() { echo "cut-release: $*" >&2; exit "${2:-1}"; }

# --- preflight: change nothing until every credential is there -------------------
gh auth status >/dev/null 2>&1 || die "gh is not logged in (gh auth login)" 3
secrets="$(gh secret list --json name -q '.[].name')"
missing=()
for s in APPLE_TEAM_ID APPLE_DEVELOPER_CERTIFICATE_P12_BASE64 APPLE_DEVELOPER_CERTIFICATE_PASSWORD \
         APPLE_API_KEY_ID APPLE_API_ISSUER_ID APPLE_API_PRIVATE_KEY_BASE64 SPARKLE_PRIVATE_ED_KEY; do
  grep -qx "$s" <<<"$secrets" || missing+=("$s")
done
if ((${#missing[@]})); then
  if ((dry)); then say "warning: missing Actions secrets: ${missing[*]}"
  else die "missing Actions secrets: ${missing[*]} (gh secret set <name>)" 3; fi
fi

# --- a throwaway worktree at origin/main -------------------------------------------
git fetch --quiet origin main --tags
wt="$(mktemp -d "${TMPDIR:-/tmp}/cargo-cut.XXXXXX")"
cleanup() { git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1 || true; rm -rf "$wt"; }
trap cleanup EXIT
git worktree add --quiet --detach "$wt" origin/main
cd "$wt"

current="$(cat VERSION)"
waiting="$(node Vendor/factory/changelog.mjs --notes next 2>/dev/null || true)"

if [[ -n "$waiting" ]]; then
  version="${want:-$(node Vendor/factory/version.mjs --next)}"
  node Vendor/factory/version.mjs --check "$version" >/dev/null
  say "$current -> $version. Waiting updates:"
  echo "$waiting"
  if ((dry)); then say "dry run: would commit 'chore: release $version', wait for green, then start release.yml"; exit 0; fi
  printf '%s\n' "$version" > VERSION
  node Vendor/factory/changelog.mjs --stamp "$version"
  { printf '## %s - %s\n\n' "$version" "$(date +%F)"
    node Vendor/factory/changelog.mjs --notes "$version"
    printf '\n'; } > "$wt.section"
  # The new section goes above the newest released one.
  awk -v section="$wt.section" '
    function put() { while ((getline line < section) > 0) print line; done = 1 }
    !done && /^## / { put() }
    { print }
    END { if (!done) { print ""; put() } }
  ' CHANGELOG.md > CHANGELOG.md.new && mv CHANGELOG.md.new CHANGELOG.md
  rm -f "$wt.section"
  git add VERSION CHANGELOG.md changelog/updates
  CARGO_RELEASE=1 git commit --quiet -m "chore: release $version" -m "Changelog: none" -m "Parity: none"
  git push --quiet origin HEAD:main
  sha="$(git rev-parse HEAD)"
  say "pushed the release commit $sha"
else
  [[ -z "$want" ]] || die "no waiting updates in changelog/updates/; nothing to release as $want"
  version="$current"
  if gh release view "v$version" >/dev/null 2>&1; then
    say "v$version is released and no updates wait. Nothing to do."; exit 0
  fi
  sha="$(git log -1 --format=%H --grep="^chore: release $version\$" origin/main)"
  [[ -n "$sha" ]] || die "no release commit for $version and no waiting updates"
  say "resume: v$version has a release commit ($sha) and no GitHub Release"
  if ((dry)); then say "dry run: would wait for green on $sha, then start release.yml"; exit 0; fi
fi

# --- 1. green -------------------------------------------------------------------------
if git ls-remote --exit-code --tags origin "refs/tags/v$version" >/dev/null 2>&1; then
  say "tag v$version exists: it was cut after the check passed"
elif ((allow_red)); then
  say "warning: --allow-red, not checking $sha"
else
  for _ in $(seq 1 120); do
    if out="$(node Vendor/factory/version.mjs --green "$sha")"; then say "$out"; break; fi
    case "$out" in
      *concluded*) die "$out. Fix main, then run again (or --allow-red in an emergency)" ;;
    esac
    say "$out; waiting"; sleep 30
  done
  node Vendor/factory/version.mjs --green "$sha" >/dev/null || die "the checks did not finish in 60 minutes; run again"
fi

# --- 2. ship ----------------------------------------------------------------------------
if git ls-remote --exit-code --tags origin "refs/tags/v$version" >/dev/null 2>&1; then
  gh workflow run release.yml --ref "v$version" -f publish=true
elif [[ "$(git rev-parse origin/main)" == "$sha" ]] && git fetch --quiet origin main && [[ "$(git rev-parse origin/main)" == "$sha" ]]; then
  # The workflow builds main, then tags v<version> and publishes.
  gh workflow run release.yml --ref main -f publish=true
else
  # main moved on: tag the release commit, which starts the workflow on it.
  git tag -a "v$version" -m "Cargo $version" "$sha"
  git push --quiet origin "v$version"
fi
say "started the release of v$version. Watch: gh run watch \$(gh run list -w release.yml -L 1 --json databaseId -q '.[0].databaseId')"

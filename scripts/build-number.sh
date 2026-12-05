#!/bin/zsh
# Prints the build identity for this checkout as two lines:
#   <build>   the commit count (CFBundleVersion), from Vendor/factory/version.mjs
#   <commit>  short SHA, "-dirty" when the tree has changes (CargoCommit)
# The count alone is ambiguous across branches; the SHA settles it.
#
# It also writes Config/Version.xcconfig (MARKETING_VERSION from VERSION,
# CURRENT_PROJECT_VERSION = the build), which Config/Cargo.xcconfig includes
# for all five targets. Run it before every xcodebuild. The HouseKit release
# workflow runs it as its build-number-command, so the file exists before the
# archive. version.mjs refuses a shallow clone.
set -euo pipefail
cd "$(dirname "$0")/.."
node Vendor/factory/version.mjs --xcconfig Config/Version.xcconfig >/dev/null
build="$(node Vendor/factory/version.mjs --json | sed -E 's/.*"build":([0-9]+).*/\1/')"
commit="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then commit="$commit-dirty"; fi
print -- "$build"
print -- "$commit"

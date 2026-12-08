#!/bin/sh
# Keep Spotlight out of the build output folders. A build writes thousands of
# files there, and mdworker and fseventsd index each one while the build and a
# stream compete for the CPU. Each folder gets a `.metadata_never_index` file.
# The build scripts call this before they build. Usage: scripts/no-spotlight.sh <folder>...
set -eu
for folder in "$@"; do
  mkdir -p "$folder"
  [ -e "$folder/.metadata_never_index" ] || : > "$folder/.metadata_never_index"
done

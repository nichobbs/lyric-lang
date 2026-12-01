#!/usr/bin/env bash
# Prints the cache key digest for the Maven local repository (~/.m2/repository).
#
# The cache holds what `lyric restore --target jvm` (through resolver/) and the
# resolver build download, so the key covers exactly the inputs that decide
# those downloads: resolver/pom.xml, every `[maven]` / `[maven.options]` table
# in the tracked lyric.toml manifests, and any tracked lyric.lock.  A manifest
# edit that does not touch a [maven] table keeps the key, so the cache is not
# discarded by a version bump.
set -euo pipefail

cd "$(dirname "$0")/../.."

{
  cat resolver/pom.xml
  while IFS= read -r manifest; do
    awk -v f="$manifest" '
      /^\[/ { on = ($0 ~ /^\[maven(\.|\])/) }
      on    { print f ": " $0 }
    ' "$manifest"
  done < <(git ls-files '*lyric.toml' | LC_ALL=C sort)
  while IFS= read -r lock; do
    echo "lock $lock"
    cat "$lock"
  done < <(git ls-files '*lyric.lock' | LC_ALL=C sort)
} | if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1

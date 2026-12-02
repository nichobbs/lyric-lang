#!/usr/bin/env bash
# Prints every tracked lyric.toml that declares a `[maven]` (or `[maven.*]`)
# table, one path per line, sorted.  The warming job restores each of them; the
# cache key digests the same tables (maven-cache-key.sh).
set -euo pipefail

cd "$(dirname "$0")/../.."

git ls-files '*lyric.toml' | LC_ALL=C sort | while IFS= read -r manifest; do
  if grep -qE '^\[maven(\.[A-Za-z_-]+)?\]' "$manifest"; then
    echo "$manifest"
  fi
done

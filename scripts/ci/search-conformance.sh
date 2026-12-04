#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# search-conformance.sh — run Testing.Conformance.Search against lyric-search's
# Elasticsearch and Meilisearch backends (lyric-search/conformance/), over HTTP,
# against the stateful fakes in lyric-search/conformance/src.
#
#   bash scripts/ci/search-conformance.sh                  # --target dotnet
#   bash scripts/ci/search-conformance.sh --target jvm
#
# `elasticsearch` and `meilisearch` are mutually exclusive features of
# lyric-search, built into the one library directory, so lyric-search is built
# for each backend before that backend's run, and the two runs are serial.  Both
# always run, so one failing backend does not hide the other.  Everything after
# the script's own arguments is forwarded to `lyric test`.
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run the search conformance suites" >&2
  exit 1
fi

overall=0
run_backend() {
  local name="$1"
  shift
  echo "=== lyric-search conformance: $name"
  if ! "$lyric_bin" build --manifest lyric-search/lyric.toml "$@" "${TARGET_ARGS[@]}"; then
    echo "::error::lyric-search failed to build for $name"
    overall=1
    return
  fi
  if ! "$lyric_bin" test --manifest lyric-search/conformance/lyric.toml "$@" "${TARGET_ARGS[@]}"; then
    echo "::error::the $name backend failed the SearchClient conformance suite"
    overall=1
  fi
}

# The script's arguments (`--target jvm`) go to the build as well as the test.
TARGET_ARGS=("$@")
run_backend elasticsearch
run_backend meilisearch --no-default-features --features meilisearch
exit "$overall"

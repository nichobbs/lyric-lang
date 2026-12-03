#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# enum-package-order-e2e.sh - an enum declared in one project package, held by
# a record of a second and matched in a third must behave the same whatever
# order `[project.packages]` lists them in (#9069 item 1).  Builds the fixture
# in `scripts/ci/enum-package-order-project` with the declaring package listed
# first and last, on each target named, and checks the program's output.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/enum-package-order-e2e.sh [dotnet] [jvm]
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(dotnet jvm)
work="$(mktemp -d "${TMPDIR:-/tmp}/enum-package-order.XXXXXX")"
trap 'rm -rf "$work"' EXIT

for target in "${targets[@]}"; do
  for order in decl-first decl-last; do
    rm -rf "$work/p"
    cp -r scripts/ci/enum-package-order-project "$work/p"
    cp "$work/p/lyric.$order.toml" "$work/p/lyric.toml"
    (cd "$work/p" && "$lyric_bin" build --manifest lyric.toml --target "$target" -o "$work/out-$target-$order" >/dev/null)
    if [ "$target" = jvm ]; then
      java -jar "$work/out-$target-$order" > "$work/$target-$order.txt"
    else
      dotnet exec "$work/out-$target-$order" > "$work/$target-$order.txt"
    fi
    printf 'beta\ngamma\nalpha\n' | diff -u - "$work/$target-$order.txt" || {
      echo "::error::$target, $order: wrong output"
      exit 1
    }
    echo "enum package order ($target, $order): ok"
  done
done

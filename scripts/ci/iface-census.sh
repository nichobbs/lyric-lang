#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# iface-census.sh: the dependency-items census stays at parity (docs/70 phase 5b, D1171).
#
# `lyric interface census` compares, per package, the declarations the contract metadata
# gives a consumer with the ones `Lyric.IfaceItems` builds from the package interface.  The
# compiler's own packages are at parity (115 of 115 when this check was added), so any
# difference is a regression of the format, the producer or the items builder.
#
# The check runs over the self-hosted compiler bundle the staged toolchain carries.  A bundle
# the released seed built has interfaces of format 8 or 9, which carry no attributes (the
# census would report the missing source order and flags, not a regression), so the check is
# skipped, with a notice, unless every interface in the bundle is format 10 or later.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/iface-census.sh
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
bundle="$(dirname "$lyric_bin")/selfhosted/Lyric.Compiler.dll"
if [ ! -f "$bundle" ]; then
  echo "SKIP the staged compiler bundle is not at $bundle"
  exit 0
fi

dump="$("$lyric_bin" interface dump "$bundle" 2>/dev/null)" || { echo "FAIL interface dump of $bundle failed"; exit 1; }
total="$(grep -c '^interface ' <<<"$dump")"
current="$(grep -c '^interface .* (format 1[0-9])' <<<"$dump")"
if [ "$total" -eq 0 ] || [ "$total" -ne "$current" ]; then
  echo "SKIP $current of $total interfaces in the bundle are format 10 or later (a seed-built bundle)"
  exit 0
fi

# The compiler's signatures name extern types the standard library declares (`Map`, `Task`), so the
# census reads the standard library's interfaces for their names: built here by the binary under
# test, since the toolchain's own copy may be the seed's.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if ! "$lyric_bin" build --manifest lyric-stdlib/lyric.full.toml -o "$work/Lyric.Stdlib.dll" --target dotnet --no-restore > "$work/build.log" 2>&1; then
  echo "FAIL building the standard library for the census failed"; tail -20 "$work/build.log"; exit 1
fi

out="$("$lyric_bin" interface census --verbose --with "$work/Lyric.Stdlib.dll" "$bundle" 2>&1)"
status=$?
echo "$(tail -1 <<<"$out")"
if [ "$status" -ne 0 ]; then
  echo "FAIL the census differs from parity:"
  grep -E '^(  [-+~!] |[A-Za-z][A-Za-z0-9.]*: )' <<<"$out" | grep -v ' 0 only in the contract, 0 only in the interface, 0 inexpressible' | head -60
  exit 1
fi
echo "PASS every package of the compiler bundle matches its interface"

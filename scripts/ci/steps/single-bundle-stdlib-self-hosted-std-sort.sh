#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Single-bundle stdlib (self-hosted Std.Sort)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
mkdir -p "$work/out"
cat > "$work/prog.l" <<'LYR'
package SortProg
import Std.Core
import Std.Sort
import Std.Console as Console
func main(): Unit {
  val s = sortInts([3, 1, 2, 5, 4])
  var i = 0
  while i < s.length {
    Console.println(toString(s[i]))
    i = i + 1
  }
}
LYR
# Post-collapse (D111): stdlib is the single Lyric.Stdlib.dll bundle, so a
# program importing Std.Sort links that one assembly — not a per-package
# Lyric.Stdlib.Sort.dll.  Build the bundle beside the program and run it.
"$lyric_bin" build --manifest lyric-stdlib/lyric.full.toml \
  -o "$work/out/Lyric.Stdlib.dll" --target dotnet --no-restore
if [ ! -f "$work/out/Lyric.Stdlib.dll" ]; then
  echo "::error::single stdlib bundle not produced"
  exit 1
fi
"$lyric_bin" build "$work/prog.l" -o "$work/out/prog.dll"
got="$(cd "$work/out" && dotnet prog.dll | tr '\n' ' ' | sed 's/ *$//')"
echo "sort output: '$got'"
if [ "$got" != "1 2 3 4 5" ]; then
  echo "::error::self-hosted Std.Sort returned '$got', expected '1 2 3 4 5'"
  exit 1
fi
echo "self-hosted Std.Sort returns sorted output (single bundle)"

#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Shipped Std.Sort via default toolchain (#2592)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
# Post-collapse (D111): Std.Sort ships inside the single Lyric.Stdlib.dll
# bundle, not a per-package Lyric.Stdlib.Sort.dll.
if [ ! -f "$(dirname "$lyric_bin")/Lyric.Stdlib.dll" ]; then
  echo "::error::Lyric.Stdlib.dll bundle not staged in the toolchain lib dir"
  exit 1
fi
work="$(mktemp -d)"
cat > "$work/s.l" <<'LYR'
package S
import Std.Console as Console
import Std.Sort as Sort
func main(): Unit {
  val r = Sort.sortInts([5, 3, 1, 4, 2])
  var acc = ""
  var i = 0
  while i < r.length {
    acc = acc + toString(r[i])
    if i < r.length - 1 { acc = acc + " " }
    i = i + 1
  }
  Console.println(acc)
}
LYR
# `lyric run` prints a "built <path>" progress line before the
# program's stdout, so take the last line (the program output).
got="$("$lyric_bin" run "$work/s.l" | tail -1 | tr -d '\r\n')"
echo "shipped Std.Sort printed: '$got'"
if [ "$got" != "1 2 3 4 5" ]; then
  echo "::error::shipped Std.Sort returned '$got', expected '1 2 3 4 5'"
  exit 1
fi
echo "Std.Sort resolves and sorts through the default shipped toolchain"

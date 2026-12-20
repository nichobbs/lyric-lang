#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Union/record concrete-collection construct+match (D-progress-480)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
cat > "$work/uc.l" <<'LYR'
package UC
import Std.Collections
import Std.Console as Console
record Box { tags: List[Int] }
union Shape {
  case Circle(tags: List[Int])
  case Empty
}
func boxCount(b: in Box): Int { b.tags.count }
func shapeCount(s: in Shape): Int {
  match s {
    case Circle(tags) -> tags.count
    case Empty -> 0
  }
}
func main(): Unit {
  val b = Box(tags = [1, 2, 3])
  val c = Circle(tags = [4, 5])
  Console.println(toString(boxCount(b)) + " " + toString(shapeCount(c)))
}
LYR
out="$("$lyric_bin" run "$work/uc.l" 2>&1 | tail -1)"
echo "union/record program printed: '$out'"
if [ "$out" != "3 2" ]; then
  echo "::error::union/record concrete-collection construct+match returned '$out' (expected '3 2'); #2592 slice-1 regressed"
  exit 1
fi
echo "non-generic union/record concrete-collection field construct+match works"

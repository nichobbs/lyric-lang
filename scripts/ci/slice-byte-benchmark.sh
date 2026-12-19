#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# slice-byte-benchmark.sh - a slice of a scalar crosses the JVM host boundary as one bulk copy, not an element loop (D1521, D1524, #9245,
# #10187).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/slice-byte-benchmark.sh
#
# Two checks, neither of which needs a socket:
#
#   1. The bytecode of a program that passes a slice of each scalar element type to a host array method and takes the result back has no
#      per-element boxing (`Byte.valueOf`, `Integer.intValue`, ...): the loop that made `Std.TcpHost` 3.5-8.5x slower than dotnet at
#      16 KiB and above.
#   2. `benchmarks/bench_slice_byte.l` on `--target jvm`: the crossing of a 256 KiB slice of `Byte`, `Int` and `Double` elements, twenty
#      times, costs no more than `max_ratio` times the loop that reads the same elements (min of the runs of each, so a noisy runner's slow
#      runs do not count).  The boxing representation measured 36x the loop (72.8 ms against 2.0 ms on one machine, a `slice[Int]`
#      crossing); the primitive-array one measures 2x to 5x (a loaded runner is the high end), so 16x catches a return to element-wise
#      boxing with a wide margin for the runner.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
max_ratio="${SLICE_BYTE_MAX_RATIO:-16}"
work="$(mktemp -d "${TMPDIR:-/tmp}/slice-byte-bench.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# One crossing program per scalar element type: a slice goes to a host array method and back, and the bytecode must name no box method of
# the element's class.  <name> <Lyric element> <literal> <boxed class> <box methods regex> <printed value>.  `Float` is not here: the host
# overload resolver picks `copyOf(T[], int)` for it (the slice crosses boxed on purpose, see D1524), so its crossing is not a bulk copy.
check_crossing() {
  local name="$1" el="$2" lit="$3" cls="$4" printed="$5"
  cat > "$work/crossing_$name.l" <<LYRIC
package Crossing$name

import Std.Core

extern type JArrays = "java.util.Arrays"

func main(): Int {
  val xs: slice[$el] = [$lit]
  val ys: slice[$el] = JArrays.copyOf(xs, 3)
  println(toString(ys[2]))
  0
}
LYRIC
  "$lyric_bin" build --target jvm "$work/crossing_$name.l" -o "$work/crossing_$name.jar" > /dev/null 2>&1
  java -jar "$work/crossing_$name.jar" 2> /dev/null | grep -qx "$printed" || {
    echo "::error::the $el crossing program did not print the element it copied"
    exit 1
  }
  mkdir "$work/x_$name"
  (cd "$work/x_$name" && unzip -q "../crossing_$name.jar")
  javap -c -p -cp "$work/x_$name" "Crossing$name" > "$work/crossing_$name.javap"
  if grep -E "java/lang/$cls\.(valueOf|[a-z]+Value)" "$work/crossing_$name.javap"; then
    echo "::error::the slice[$el] crossing boxes each element (an element loop is back)"
    exit 1
  fi
  grep -q 'java/util/Arrays.copyOf' "$work/crossing_$name.javap" || {
    echo "::error::the $el crossing program does not call the host method, so the bytecode check proves nothing"
    exit 1
  }
  echo "bytecode: the slice[$el] crossing has no per-element boxing"
}
check_crossing Byte Byte '1.toByte(), 2.toByte(), 200.toByte()' Byte 200
check_crossing Int Int '1, 2, 300000' Integer 300000
check_crossing Long Long '1i64, 2i64, 9000000000i64' Long 9000000000
check_crossing Double Double '1.5, 2.5, 3.25' Double 3.25
check_crossing Char Char "'a', 'b', 'c'" Character c
check_crossing Bool Bool 'true, false, true' Boolean true

"$lyric_bin" bench --target jvm benchmarks/bench_slice_byte.l --runs 5 --warmup 2 > "$work/bench.log" 2>&1 || {
  cat "$work/bench.log"
  echo "::error::lyric bench --target jvm benchmarks/bench_slice_byte.l failed"
  exit 1
}
grep '^benchSlice' "$work/bench.log"
ms_of() { # <bench name>: the min of its runs, in microseconds
  grep "^$1 " "$work/bench.log" | sed -E 's/.*min=([0-9.]+)(ns|us|µs|ms|s) .*/\1 \2/' | awk '{
    v = $1; u = $2
    if (u == "ns") v = v / 1000; else if (u == "ms") v = v * 1000; else if (u == "s") v = v * 1000000
    printf "%.0f\n", v }'
}
for el in Byte Int Double; do
  crossing="$(ms_of benchSlice${el}Crossing)"
  loop="$(ms_of benchSlice${el}Sum)"
  [ -n "$crossing" ] && [ -n "$loop" ] && [ "$loop" -gt 0 ] || {
    cat "$work/bench.log"
    echo "::error::could not read the benchmark's results"
    exit 1
  }
  echo "slice[$el]: crossing ${crossing} us, loop ${loop} us, bar ${max_ratio}x"
  if [ "$crossing" -gt $((loop * max_ratio)) ]; then
    echo "::error::a slice[$el] crossing costs more than ${max_ratio}x the loop over the same elements"
    exit 1
  fi
done
echo "slice benchmark: ok"

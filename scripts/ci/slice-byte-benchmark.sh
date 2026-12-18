#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# slice-byte-benchmark.sh - a `slice[Byte]` crosses the JVM host boundary as one bulk copy, not an element loop (D1521, #9245).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/slice-byte-benchmark.sh
#
# Two checks, neither of which needs a socket:
#
#   1. The bytecode of a program that passes a `slice[Byte]` to a host `byte[]` method and takes the result back has no per-element
#      boxing (`Byte.valueOf`, `Byte.byteValue`): the loop that made `Std.TcpHost` 3.5-8.5x slower than dotnet at 16 KiB and above.
#   2. `benchmarks/bench_slice_byte.l` on `--target jvm`: the crossing of a 256 KiB slice, twenty times, costs no more than
#      `max_ratio` times the loop that reads the same bytes (min of the runs of each, so a noisy runner's slow runs do not count).  The
#      boxing representation measured 36x the loop (72.8 ms against 2.0 ms on one machine, a `slice[Int]` crossing, which still boxes);
#      the `byte[]` one measures 2x to 5x (4.4 to 11 ms, a loaded runner is the high end), so 16x catches a return to element-wise boxing with a wide margin for the runner.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
max_ratio="${SLICE_BYTE_MAX_RATIO:-16}"
work="$(mktemp -d "${TMPDIR:-/tmp}/slice-byte-bench.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/crossing.l" <<'LYRIC'
package Crossing

import Std.Core

extern type JArrays = "java.util.Arrays"

func main(): Int {
  val xs: slice[Byte] = [1.toByte(), 2.toByte(), 200.toByte()]
  val ys: slice[Byte] = JArrays.copyOf(xs, 3)
  println(toString(ys[2].toInt()))
  0
}
LYRIC
"$lyric_bin" build --target jvm "$work/crossing.l" -o "$work/crossing.jar" > /dev/null 2>&1
java -jar "$work/crossing.jar" 2> /dev/null | grep -qx 200 || {
  echo "::error::the crossing program did not print the byte it copied"
  exit 1
}
mkdir "$work/x"
(cd "$work/x" && unzip -q ../crossing.jar)
javap -c -p -cp "$work/x" Crossing > "$work/crossing.javap"
if grep -E 'java/lang/Byte\.(valueOf|byteValue)' "$work/crossing.javap"; then
  echo "::error::the slice[Byte] crossing boxes each element (an element loop is back)"
  exit 1
fi
grep -q 'java/util/Arrays.copyOf' "$work/crossing.javap" || {
  echo "::error::the crossing program does not call the host method, so the bytecode check proves nothing"
  exit 1
}
echo "bytecode: the slice[Byte] crossing has no per-element boxing"

"$lyric_bin" bench --target jvm benchmarks/bench_slice_byte.l --runs 5 --warmup 2 > "$work/bench.log" 2>&1 || {
  cat "$work/bench.log"
  echo "::error::lyric bench --target jvm benchmarks/bench_slice_byte.l failed"
  exit 1
}
grep '^benchSliceByte' "$work/bench.log"
ms_of() { # <bench name>: the min of its runs, in microseconds
  grep "^$1 " "$work/bench.log" | sed -E 's/.*min=([0-9.]+)(ns|us|µs|ms|s) .*/\1 \2/' | awk '{
    v = $1; u = $2
    if (u == "ns") v = v / 1000; else if (u == "ms") v = v * 1000; else if (u == "s") v = v * 1000000
    printf "%.0f\n", v }'
}
crossing="$(ms_of benchSliceByteCrossing)"
loop="$(ms_of benchSliceByteSum)"
[ -n "$crossing" ] && [ -n "$loop" ] && [ "$loop" -gt 0 ] || {
  cat "$work/bench.log"
  echo "::error::could not read the benchmark's results"
  exit 1
}
echo "crossing ${crossing} us, loop ${loop} us, bar ${max_ratio}x"
if [ "$crossing" -gt $((loop * max_ratio)) ]; then
  echo "::error::a slice[Byte] crossing costs more than ${max_ratio}x the loop over the same bytes"
  exit 1
fi
echo "slice[Byte] benchmark: ok"

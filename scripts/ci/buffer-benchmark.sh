#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# buffer-benchmark.sh - an element of a `buffer[Int]` is read and written without boxing on the JVM (D1523, #8821).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/buffer-benchmark.sh
#
# Two checks:
#
#   1. The bytecode of a loop over a `buffer[Int]` has no `Integer.valueOf` / `Integer.intValue`: the boxing that every element write
#      paid when the storage was a list of boxed elements.
#   2. `benchmarks/bench_buffer.l` on `--target jvm`:
#        - `benchBufferInPlaceWrites` allocates at most `max_alloc` bytes per run.  The boxed storage allocated 16,068,879 B per run
#          (one `Integer` per write over 1,000,000 writes); the primitive storage measures 120,231 B (the buffer itself).  The
#          allocation is the stable signal, so the bar sits at 1 MB, well clear of the measured value and far below the boxed one.
#        - it costs at most `max_ratio` times `benchArrayInPlaceWrites` (min of the runs of each, so a noisy runner's slow runs do not
#          count).  The boxed storage measured 9.33 ms against 0.375 ms for the array (25x); the primitive storage measures 2.23 ms
#          against 0.246 ms (9x) on a run, 1.5x on another (the JIT decides how far the loop is optimised), the rest being the handle, the share check
#          and the bounds check per write.  The bar is 16x on the best of three runs.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
max_ratio="${BUFFER_MAX_RATIO:-16}"
max_alloc="${BUFFER_MAX_ALLOC:-1000000}"
work="$(mktemp -d "${TMPDIR:-/tmp}/buffer-bench.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/loop.l" <<'LYRIC'
package Loop

import Std.Core
import Std.Buffer

func main(): Int {
  var b = filled(8, 0)
  var i = 0
  while i < 8 {
    b[i] = b[i] + i
    i = i + 1
  }
  println(toString(b[7]))
  0
}
LYRIC
"$lyric_bin" build --target jvm "$work/loop.l" -o "$work/loop.jar" > /dev/null 2>&1
java -jar "$work/loop.jar" 2> /dev/null | grep -qx 7 || {
  echo "::error::the buffer loop program did not print the element it wrote"
  exit 1
}
mkdir "$work/x"
(cd "$work/x" && unzip -q ../loop.jar)
javap -c -p -cp "$work/x" Loop > "$work/loop.javap"
# Only `main`: building the buffer goes through `Std.Buffer.filled`'s list of boxed elements, once.
awk '/^  public static int main\(/ {on = 1; next} /^  [a-z].*\(.*\);$/ {on = 0} on' "$work/loop.javap" > "$work/main.javap"
grep -q 'iastore' "$work/main.javap" || {
  echo "::error::the buffer loop does not store into an int[], so the bytecode check proves nothing"
  exit 1
}
if grep -E 'java/lang/Integer\.(valueOf|intValue)' "$work/main.javap"; then
  echo "::error::a buffer[Int] element access boxes (the list storage is back)"
  exit 1
fi
echo "bytecode: a buffer[Int] element access has no boxing"

us_of() { # <log> <bench name>: the min of its runs, in microseconds
  grep "^$2 " "$1" | sed -E 's/.*min=([0-9.]+)(ns|us|µs|ms|s) .*/\1 \2/' | awk '{
    v = $1; u = $2
    if (u == "ns") v = v / 1000; else if (u == "ms") v = v * 1000; else if (u == "s") v = v * 1000000
    printf "%.0f\n", v }'
}
alloc_of() { grep "^$2 " "$1" | sed -E 's/.*alloc=([0-9]+)B\/run.*/\1/'; }
# The JIT decides how far the loop is optimised, so one run's ratio swings between 1.5x and 16x on the same machine: the allocation is
# the deterministic check, and the ratio passes if any of three runs is within its bar.
ok=0
for attempt in 1 2 3; do
  log="$work/bench$attempt.log"
  "$lyric_bin" bench --target jvm benchmarks/bench_buffer.l --runs 20 --warmup 3 > "$log" 2>&1 || {
    cat "$log"
    echo "::error::lyric bench --target jvm benchmarks/bench_buffer.l failed"
    exit 1
  }
  buf="$(us_of "$log" benchBufferInPlaceWrites)"
  arr="$(us_of "$log" benchArrayInPlaceWrites)"
  alloc="$(alloc_of "$log" benchBufferInPlaceWrites)"
  [ -n "$buf" ] && [ -n "$arr" ] && [ "$arr" -gt 0 ] && [ -n "$alloc" ] || {
    cat "$log"
    echo "::error::could not read the benchmark's results"
    exit 1
  }
  echo "run $attempt: buffer ${buf} us, array ${arr} us, bar ${max_ratio}x; buffer allocation ${alloc} B/run, bar ${max_alloc}"
  if [ "$alloc" -gt "$max_alloc" ]; then
    echo "::error::writing a buffer[Int] allocates more than ${max_alloc} B per run (elements are boxed again)"
    exit 1
  fi
  if [ "$buf" -le $((arr * max_ratio)) ]; then
    ok=1
    break
  fi
done
if [ "$ok" -ne 1 ]; then
  echo "::error::a buffer[Int] write loop costs more than ${max_ratio}x the same loop over an array in three runs"
  exit 1
fi
echo "buffer benchmark: ok"

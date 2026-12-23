#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# incremental-build-benchmark.sh - the edit-to-output benchmark of #10249.
#
#   scripts/ci/incremental-build-benchmark.sh [--check] <target>... | dev
#
#   target   dotnet | jvm | native   user-program scenarios on that target
#   dev                              compiler-developer scenarios (self-tests against the staged compiler)
#   --check                          compare the result with benchmarks/incremental_build/baseline.txt and
#                                    fail when a figure is more than BENCH_TOLERANCE times its baseline
#
# User-program scenarios (fixtures in benchmarks/incremental_build/):
#   single   one package, one file, ten functions      edit: a literal in `edited()`
#   multi    one package, ten files plus main.l        edit: a literal in `edited()` in part9.l
# Each scenario is measured as: cold   `lyric clean`, then `lyric run` (build and run, no previous output)
#                               edit   the literal changes, then `lyric run`; the median of BENCH_RUNS
#                                      runs, from the edit to the program's output
#                               noop   `lyric run` with no edit (what a rebuild costs when nothing changed)
#
# Compiler-developer scenarios (need ./bin/lyric and its staged stage-1 DLLs, `make lyric`):
#   dev.selftest.<name>   `lyric test lyric-compiler/lyric/<name>_self_test.l`, the loop `make self-test` runs:
#                         parser (front end), weaver (middle end), verifier, modechecker
# `make stage1-fast` is not in this script: it takes many minutes and is run by hand (BENCH_STAGE1=1 adds it).
#
# Output: one `target.scenario.key=value` line per figure (wall time in milliseconds) on stdout and in
# $BENCH_OUT/results.txt.
#
# Environment: LYRIC [./bin/lyric]  BENCH_OUT [mktemp]  BENCH_RUNS [5]  BENCH_TOLERANCE [1.5]
# Not run by ci.yml (no size headroom, scripts/ci/check-workflow-size.sh); nightly by
# .github/workflows/incremental-bench.yml.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

check=0
targets=()
for a in "$@"; do
  case "$a" in
    --check) check=1 ;;
    *) targets+=("$a") ;;
  esac
done
[ "${#targets[@]}" -gt 0 ] || { echo "usage: incremental-build-benchmark.sh [--check] <dotnet|jvm|native|dev>..." >&2; exit 2; }

LYRIC="${LYRIC:-$REPO_ROOT/bin/lyric}"
OUT="${BENCH_OUT:-$(mktemp -d)}"
RUNS="${BENCH_RUNS:-5}"
TOLERANCE="${BENCH_TOLERANCE:-1.5}"
mkdir -p "$OUT"
RESULTS="$OUT/results.txt"
: > "$RESULTS"
FIX="$REPO_ROOT/benchmarks/incremental_build"
BASELINE="$FIX/baseline.txt"

[ -x "$LYRIC" ] || { echo "lyric binary not found at $LYRIC (set LYRIC)" >&2; exit 1; }

now_ms() { date +%s%3N; }

record() {
  echo "$1=$2" | tee -a "$RESULTS"
}

median() {
  sort -n | awk '{ a[NR] = $1 } END { print a[int((NR + 1) / 2)] }'
}

# The first clang invocation on a machine reads clang, LLVM and the linker from disk, which on a fresh CI
# runner costs seconds and would be charged to whichever scenario happens to run first. A trivial C link,
# outside the measurement, loads them; its time is logged so the effect stays visible (#10326).
# "cold" means Lyric has no previous output to reuse, not that the OS page cache is empty; the warm-up touches
# none of Lyric's caches.
warm_native_toolchain() {
  local work t0
  work="$(mktemp -d)"
  t0="$(now_ms)"
  echo 'int main(void) { return 0; }' | clang -x c - -o "$work/a.out"
  echo "native toolchain first use: $(($(now_ms) - t0)) ms (not part of any figure)" >&2
  rm -rf "$work"
}

# scenario <target> <name> <edit-file>
scenario() {
  local target="$1" name="$2" edit_file="$3"
  local dir="$FIX/$name"
  local work
  work="$(mktemp -d)"
  cp -R "$dir/." "$work/"
  local file="$work/$edit_file"
  (
    cd "$work"
    "$LYRIC" clean > /dev/null 2>&1 || true
    local t0 t1
    t0="$(now_ms)"
    "$LYRIC" run --target "$target" > "$work/out.txt" 2>&1 || { cat "$work/out.txt" >&2; exit 1; }
    t1="$(now_ms)"
    grep -q '^result ' "$work/out.txt" || { echo "no program output on $target/$name" >&2; cat "$work/out.txt" >&2; exit 1; }
    record "$target.$name.cold_ms" "$((t1 - t0))"
    t0="$(now_ms)"
    "$LYRIC" run --target "$target" > "$work/out.txt" 2>&1
    t1="$(now_ms)"
    record "$target.$name.noop_ms" "$((t1 - t0))"
    local times=() i value
    for i in $(seq 1 "$RUNS"); do
      value=$((41 + i))
      sed -i "/^pub func edited/{n;s/.*/  $value/}" "$file"
      t0="$(now_ms)"
      "$LYRIC" run --target "$target" > "$work/out.txt" 2>&1
      t1="$(now_ms)"
      grep -q "^result " "$work/out.txt" || { echo "no program output after edit" >&2; exit 1; }
      times+=("$((t1 - t0))")
    done
    record "$target.$name.edit_ms" "$(printf '%s\n' "${times[@]}" | median)"
  )
  rm -rf "$work"
}

for t in "${targets[@]}"; do
  case "$t" in
    dotnet|jvm|native)
      if [ "$t" = native ]; then warm_native_toolchain; fi
      scenario "$t" single src/main.l
      scenario "$t" multi src/part9.l
      ;;
    dev)
      for name in parser weaver verifier modechecker; do
        local_times=()
        for i in $(seq 1 "$RUNS"); do
          t0="$(now_ms)"
          "$LYRIC" test "lyric-compiler/lyric/${name}_self_test.l" > /dev/null 2>&1 || { echo "self-test $name failed" >&2; exit 1; }
          t1="$(now_ms)"
          local_times+=("$((t1 - t0))")
        done
        record "dev.selftest.${name}_ms" "$(printf '%s\n' "${local_times[@]}" | median)"
      done
      ;;
    *) echo "unknown target $t" >&2; exit 2 ;;
  esac
done

if [ "$check" -eq 1 ]; then
  [ -f "$BASELINE" ] || { echo "no baseline at $BASELINE" >&2; exit 1; }
  status=0
  while IFS='=' read -r key value; do
    base="$(grep "^$key=" "$BASELINE" | head -1 | cut -d= -f2 || true)"
    [ -n "$base" ] || { echo "NOTE: $key has no baseline"; continue; }
    if awk -v v="$value" -v b="$base" -v t="$TOLERANCE" 'BEGIN { exit !(v > b * t) }'; then
      echo "REGRESSION: $key = $value ms, baseline $base ms, tolerance x$TOLERANCE"
      status=1
    else
      echo "ok: $key = $value ms (baseline $base ms)"
    fi
  done < "$RESULTS"
  exit "$status"
fi

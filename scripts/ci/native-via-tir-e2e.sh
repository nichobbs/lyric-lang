#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-via-tir-e2e.sh - `lyric build --target native --via-tir` end to end
# (docs/70 phase 4a, D520): the functions TIR covers are lowered from TIR, the
# rest stay on the AST path, and the program prints what the AST path's does.
#
# Builds scripts/ci/native-via-tir/scalars.l twice (plain and --via-tir), runs
# both, requires identical output, and requires the via-TIR build's census to
# report every function lowered from TIR (a fallback is a regression of the lowering,
# printed with its reason).
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/native-via-tir-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${LYRIC_BIN:-./bin/lyric}"
work="$(mktemp -d "${TMPDIR:-/tmp}/via-tir.XXXXXX")"
trap 'rm -rf "$work"' EXIT
src=scripts/ci/native-via-tir/scalars.l

"$lyric_bin" build --target native --no-via-tir "$src" -o "$work/ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$src" -o "$work/tir" 2> "$work/census.txt" >/dev/null
cat "$work/census.txt"

"$work/ast" > "$work/ast.out"
"$work/tir" > "$work/tir.out"
diff -u "$work/ast.out" "$work/tir.out"
echo "outputs identical"

grep -q '^native via-TIR: 7 of 7 functions lowered from TIR' "$work/census.txt" || {
  echo "::error::expected every function of scalars.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback:' "$work/census.txt"; then
  echo "::error::scalars.l has a TIR fallback"
  exit 1
fi
# The output the program is specified to print (not only equal to the AST path's).
printf '10\n20\n500\n0\n10\n7\n20\n5\nfalse\n' | diff -u - "$work/tir.out"

# Strings and ARC (docs/70 phase 4a): the same comparison for strings.l, then the TIR build's
# IR again under AddressSanitizer against an ASan-built runtime, so a leaked, double-released or
# prematurely released string fails the run.
strsrc=scripts/ci/native-via-tir/strings.l
"$lyric_bin" build --target native --no-via-tir "$strsrc" -o "$work/s_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$strsrc" -o "$work/s_tir" 2> "$work/s_census.txt" >/dev/null
cat "$work/s_census.txt"
"$work/s_ast" > "$work/s_ast.out"
"$work/s_tir" > "$work/s_tir.out"
diff -u "$work/s_ast.out" "$work/s_tir.out"
printf 'Hello, world\nabab\nneg\nzero\npos:7\n01234\nfallback\nfirst\nshort\nabcd!\ntrue\nfalse\n4,3,1,\n' | diff -u - "$work/s_tir.out"
grep -q '^native via-TIR: 9 of 9 functions lowered from TIR' "$work/s_census.txt" || {
  echo "::error::expected every function of strings.l to be lowered from TIR"
  exit 1
}
[ -f "$work/s_tir.ll" ] || { echo "::error::LYRIC_KEEP_LL left no IR at $work/s_tir.ll"; exit 1; }
make -C lyric-rt BUILD=build-asan-tir CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=address" CC=clang build-asan-tir/lyric_rt.a
clang -O1 -g -fsanitize=address -Wno-override-module "$work/s_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/s_asan"
"$work/s_asan" > "$work/s_asan.out"
diff -u "$work/s_tir.out" "$work/s_asan.out"
echo "strings under AddressSanitizer: clean"

# By-value records (docs/70 phase 4a): construction, field reads, nested records and `.copy`
# lowered from TIR, the same comparison.  No ARC is involved, so there is no sanitizer stage.
recsrc=scripts/ci/native-via-tir/records.l
"$lyric_bin" build --target native --no-via-tir "$recsrc" -o "$work/r_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$recsrc" -o "$work/r_tir" 2> "$work/r_census.txt" >/dev/null
cat "$work/r_census.txt"
"$work/r_ast" > "$work/r_ast.out"
"$work/r_tir" > "$work/r_tir.out"
diff -u "$work/r_ast.out" "$work/r_tir.out"
printf '7\n13\n4\n3\n15\n3\n' | diff -u - "$work/r_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/r_census.txt" || {
  echo "::error::expected every function of records.l to be lowered from TIR"
  exit 1
}

# Heap records (docs/70 phase 4a): allocation with a destructor, owned reference fields and `.copy`
# as a new object, lowered from TIR, then the same IR under AddressSanitizer.
hsrc=scripts/ci/native-via-tir/heaprecords.l
"$lyric_bin" build --target native --no-via-tir "$hsrc" -o "$work/h_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$hsrc" -o "$work/h_tir" 2> "$work/h_census.txt" >/dev/null
cat "$work/h_census.txt"
"$work/h_ast" > "$work/h_ast.out"
"$work/h_tir" > "$work/h_tir.out"
diff -u "$work/h_ast.out" "$work/h_tir.out"
printf 'hi ann\n31\nann\n30\nann/core\nann/ops\nann/core\n' | diff -u - "$work/h_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/h_census.txt" || {
  echo "::error::expected every function of heaprecords.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/h_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/h_asan"
"$work/h_asan" > "$work/h_asan.out"
diff -u "$work/h_tir.out" "$work/h_asan.out"
echo "heap records under AddressSanitizer: clean"

# Unions (docs/70 phase 4a): an inline tagged value and a heap object with reference payloads,
# built and matched from TIR, then the same IR under AddressSanitizer.
usrc=scripts/ci/native-via-tir/unions.l
"$lyric_bin" build --target native --no-via-tir "$usrc" -o "$work/u_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$usrc" -o "$work/u_tir" 2> "$work/u_census.txt" >/dev/null
cat "$work/u_census.txt"
"$work/u_ast" > "$work/u_ast.out"
"$work/u_tir" > "$work/u_tir.out"
diff -u "$work/u_ast.out" "$work/u_tir.out"
printf '12\n15\n0\ntrue\nfalse\nhello\nab,ab\n-\n' | diff -u - "$work/u_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/u_census.txt" || {
  echo "::error::expected every function of unions.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/u_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/u_asan"
"$work/u_asan" > "$work/u_asan.out"
diff -u "$work/u_tir.out" "$work/u_asan.out"
echo "unions under AddressSanitizer: clean"

# Text (docs/70 phase 4a): interpolation, matching a String against literals, a Double literal
# pattern and string indexing from TIR, then the same IR under AddressSanitizer.
xsrc=scripts/ci/native-via-tir/text.l
"$lyric_bin" build --target native --no-via-tir "$xsrc" -o "$work/x_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$xsrc" -o "$work/x_tir" 2> "$work/x_census.txt" >/dev/null
cat "$work/x_census.txt"
"$work/x_ast" > "$work/x_ast.out"
"$work/x_tir" > "$work/x_tir.out"
diff -u "$work/x_ast.out" "$work/x_tir.out"
printf 'n=7 s=q!\n2\n0\n0.5\n2.5\nz\n' | diff -u - "$work/x_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/x_census.txt" || {
  echo "::error::expected every function of text.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/x_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/x_asan"
"$work/x_asan" > "$work/x_asan.out"
diff -u "$work/x_tir.out" "$work/x_asan.out"
echo "text under AddressSanitizer: clean"

# `==` through a type parameter at a record (docs/70 phase 3c, D888): the monomorphiser calls the
# record's structural `__eq`, so the heap records compare by value,
# then the same IR under AddressSanitizer.
qsrc=scripts/ci/native-via-tir/recordeqgeneric.l
"$lyric_bin" build --target native --no-via-tir "$qsrc" -o "$work/q_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$qsrc" -o "$work/q_tir" 2> "$work/q_census.txt" >/dev/null
cat "$work/q_census.txt"
"$work/q_ast" > "$work/q_ast.out"
"$work/q_tir" > "$work/q_tir.out"
diff -u "$work/q_ast.out" "$work/q_tir.out"
printf 'true\nfalse\ntrue\ntrue\nfalse\ntrue\ntrue\nfalse\ntrue\ntrue\n' | diff -u - "$work/q_tir.out"
if grep -q '^  fallback:' "$work/q_census.txt"; then
  echo "::error::recordeqgeneric.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/q_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/q_asan"
"$work/q_asan" > "$work/q_asan.out"
diff -u "$work/q_tir.out" "$work/q_asan.out"
echo "record == through a type parameter under AddressSanitizer: clean"

# `List[T].toList()` (docs/70 phase 3c, D918): a shallow copy lowered from TIR, so later writes to either list do not reach the
# other, then the same IR under AddressSanitizer.
lsrc=scripts/ci/native-via-tir/listtolist.l
"$lyric_bin" build --target native --no-via-tir "$lsrc" -o "$work/l_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$lsrc" -o "$work/l_tir" 2> "$work/l_census.txt" >/dev/null
cat "$work/l_census.txt"
"$work/l_ast" > "$work/l_ast.out"
"$work/l_tir" > "$work/l_tir.out"
diff -u "$work/l_ast.out" "$work/l_tir.out"
printf '3\n3\n2\n1\n' | diff -u - "$work/l_tir.out"
if grep -q '^  fallback:' "$work/l_census.txt"; then
  echo "::error::listtolist.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/l_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/l_asan"
"$work/l_asan" > "$work/l_asan.out"
diff -u "$work/l_tir.out" "$work/l_asan.out"
echo "List.toList under AddressSanitizer: clean"

# By-value records at the C boundary (docs/70 phase 4a, D896): calls of `extern func`s that take and return records and closures
# C calls back with records, in the platform's C ABI form, against a helper library built here; every function from TIR, the same
# output as the AST path, then under AddressSanitizer.
cbdir=scripts/ci/native-via-tir/cabi
clang -O1 -shared -fPIC "$cbdir/helper.c" -o "$work/libcabihelper.so"
export LIBRARY_PATH="$work${LIBRARY_PATH:+:$LIBRARY_PATH}" LD_LIBRARY_PATH="$work${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
"$lyric_bin" build --manifest "$cbdir/lyric.toml" --target native --no-via-tir -o "$work/cb_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --manifest "$cbdir/lyric.toml" --target native --via-tir -o "$work/cb_tir" 2> "$work/cb_census.txt" >/dev/null
cat "$work/cb_census.txt"
"$work/cb_ast" > "$work/cb_ast.out"
"$work/cb_tir" > "$work/cb_tir.out"
diff -u "$work/cb_ast.out" "$work/cb_tir.out"
printf '2\n4\n12\n1.5\n7\n8.5\n4\n10\n6\n20\n' | diff -u - "$work/cb_tir.out"
if grep -q '^  fallback:' "$work/cb_census.txt"; then
  echo "::error::the cabi project has a TIR fallback"
  exit 1
fi
[ -f "$work/cb_tir.ll" ] || { echo "::error::LYRIC_KEEP_LL left no IR at $work/cb_tir.ll"; exit 1; }
clang -O1 -g -fsanitize=address -Wno-override-module "$work/cb_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -L"$work" -lcabihelper -lm -lpthread -ldl -o "$work/cb_asan"
"$work/cb_asan" > "$work/cb_asan.out"
diff -u "$work/cb_tir.out" "$work/cb_asan.out"
echo "by-value records at the C boundary under AddressSanitizer: clean"

# `==` and `!=` on a record with identity (docs/70 phase 4a, D895): a pointer compare, written directly and at a type parameter;
# every function from TIR, the same output as the AST path, then under AddressSanitizer.
idsrc=scripts/ci/native-via-tir/identityeq.l
"$lyric_bin" build --target native --no-via-tir "$idsrc" -o "$work/id_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$idsrc" -o "$work/id_tir" 2> "$work/id_census.txt" >/dev/null
cat "$work/id_census.txt"
"$work/id_ast" > "$work/id_ast.out"
"$work/id_tir" > "$work/id_tir.out"
diff -u "$work/id_ast.out" "$work/id_tir.out"
printf 'false\ntrue\nfalse\ntrue\ntrue\nfalse\n5\n' | diff -u - "$work/id_tir.out"
if grep -q '^  fallback:' "$work/id_census.txt"; then
  echo "::error::identityeq.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/id_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/id_asan"
"$work/id_asan" > "$work/id_asan.out"
diff -u "$work/id_tir.out" "$work/id_asan.out"
echo "identity record == under AddressSanitizer: clean"

# `buffer[T]` (docs/70 phase 4a, D899): reads, writes and copy on write, `length`, `for` over a snapshot, `Std.Buffer`,
# every function from TIR, the same output as the AST path, then under AddressSanitizer.
bsrc=scripts/ci/native-via-tir/buffers.l
"$lyric_bin" build --target native --no-via-tir "$bsrc" -o "$work/b_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$bsrc" -o "$work/b_tir" 2> "$work/b_census.txt" >/dev/null
cat "$work/b_census.txt"
"$work/b_ast" > "$work/b_ast.out"
"$work/b_tir" > "$work/b_tir.out"
diff -u "$work/b_ast.out" "$work/b_tir.out"
printf '0\n100\n6\n4\n119\n7\n2\n3\n31\n3\n13\n' | diff -u - "$work/b_tir.out"
if grep -q '^  fallback:' "$work/b_census.txt"; then
  echo "::error::buffers.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/b_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/b_asan"
"$work/b_asan" > "$work/b_asan.out"
diff -u "$work/b_tir.out" "$work/b_asan.out"
echo "buffer[T] under AddressSanitizer: clean"

# A generic function instantiated at an extern generic type (docs/70 phase 4a, D897): the instance takes the AST monomorphiser's
# name, so it and its callers lower from TIR; every function from TIR, the same output as the AST path, then under AddressSanitizer.
xisrc=scripts/ci/native-via-tir/externinst.l
"$lyric_bin" build --target native --no-via-tir "$xisrc" -o "$work/xi_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$xisrc" -o "$work/xi_tir" 2> "$work/xi_census.txt" >/dev/null
cat "$work/xi_census.txt"
"$work/xi_ast" > "$work/xi_ast.out"
"$work/xi_tir" > "$work/xi_tir.out"
diff -u "$work/xi_ast.out" "$work/xi_tir.out"
printf 'true\nfalse\ntrue\ntrue\ntrue\nfalse\ntrue\ntrue\n' | diff -u - "$work/xi_tir.out"
if grep -q '^  fallback:' "$work/xi_census.txt"; then
  echo "::error::externinst.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/xi_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/xi_asan"
"$work/xi_asan" > "$work/xi_asan.out"
diff -u "$work/xi_tir.out" "$work/xi_asan.out"
echo "extern generic instances under AddressSanitizer: clean"

# A bare `default()` placeholder, a declared function used as a value and an `Option` of a function (docs/70 phase 4a, D904): every function from
# TIR, the same output as the AST path, then under AddressSanitizer.
plsrc=scripts/ci/native-via-tir/placeholders.l
"$lyric_bin" build --target native --no-via-tir "$plsrc" -o "$work/pl_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$plsrc" -o "$work/pl_tir" 2> "$work/pl_census.txt" >/dev/null
cat "$work/pl_census.txt"
"$work/pl_ast" > "$work/pl_ast.out"
"$work/pl_tir" > "$work/pl_tir.out"
diff -u "$work/pl_ast.out" "$work/pl_tir.out"
printf '13\n0\n42\nhey!\n10\n5\n4\n' | diff -u - "$work/pl_tir.out"
if grep -q '^  fallback:' "$work/pl_census.txt"; then
  echo "::error::placeholders.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/pl_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/pl_asan"
"$work/pl_asan" > "$work/pl_asan.out"
diff -u "$work/pl_tir.out" "$work/pl_asan.out"
echo "placeholders and function values under AddressSanitizer: clean"

# Enums (docs/70 phase 4a): an enum is its ordinal and a case pattern compares it.
esrc=scripts/ci/native-via-tir/enums.l
"$lyric_bin" build --target native --no-via-tir "$esrc" -o "$work/e_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$esrc" -o "$work/e_tir" 2> "$work/e_census.txt" >/dev/null
cat "$work/e_census.txt"
"$work/e_ast" > "$work/e_ast.out"
"$work/e_tir" > "$work/e_tir.out"
diff -u "$work/e_ast.out" "$work/e_tir.out"
printf '10\n20\n10\n' | diff -u - "$work/e_tir.out"
grep -q '^native via-TIR: 3 of 3 functions lowered from TIR' "$work/e_census.txt" || {
  echo "::error::expected every function of enums.l to be lowered from TIR"
  exit 1
}

# Tuples (docs/70 phase 4a): construction, destructuring lets and tuple patterns, then the same
# IR under AddressSanitizer.
tsrc=scripts/ci/native-via-tir/tuples.l
"$lyric_bin" build --target native --no-via-tir "$tsrc" -o "$work/t_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$tsrc" -o "$work/t_tir" 2> "$work/t_census.txt" >/dev/null
cat "$work/t_census.txt"
"$work/t_ast" > "$work/t_ast.out"
"$work/t_tir" > "$work/t_tir.out"
diff -u "$work/t_ast.out" "$work/t_tir.out"
printf 'n5=5\n4,3\nzero:n0\none\nn9/9\n123\n' | diff -u - "$work/t_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/t_census.txt" || {
  echo "::error::expected every function of tuples.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/t_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/t_asan"
"$work/t_asan" > "$work/t_asan.out"
diff -u "$work/t_tir.out" "$work/t_asan.out"
echo "tuples under AddressSanitizer: clean"

# Closures (docs/70 phase 4a): function types, lambdas with reference and scalar captures and calls
# through function values, then the same IR under AddressSanitizer.
csrc=scripts/ci/native-via-tir/closures.l
"$lyric_bin" build --target native --no-via-tir "$csrc" -o "$work/c_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$csrc" -o "$work/c_tir" 2> "$work/c_census.txt" >/dev/null
cat "$work/c_census.txt"
"$work/c_ast" > "$work/c_ast.out"
"$work/c_tir" > "$work/c_tir.out"
diff -u "$work/c_ast.out" "$work/c_tir.out"
printf '15\n21\nn=7\nhi there\n12\nran\np-x\nmarked\n203\n' | diff -u - "$work/c_tir.out"
grep -q '^native via-TIR: 10 of 10 functions lowered from TIR' "$work/c_census.txt" || {
  echo "::error::expected every function of closures.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/c_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/c_asan"
"$work/c_asan" > "$work/c_asan.out"
diff -u "$work/c_tir.out" "$work/c_asan.out"
echo "closures under AddressSanitizer: clean"

# out/inout parameters and assignment to record fields (docs/70 phase 4a), then the same IR under
# AddressSanitizer.
isrc=scripts/ci/native-via-tir/inout.l
"$lyric_bin" build --target native --no-via-tir "$isrc" -o "$work/i_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$isrc" -o "$work/i_tir" 2> "$work/i_census.txt" >/dev/null
cat "$work/i_census.txt"
"$work/i_ast" > "$work/i_ast.out"
"$work/i_tir" > "$work/i_tir.out"
diff -u "$work/i_ast.out" "$work/i_tir.out"
printf '3\n42\nbc\n4t!!\ndt!!\n' | diff -u - "$work/i_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/i_census.txt" || {
  echo "::error::expected every function of inout.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/i_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/i_asan"
"$work/i_asan" > "$work/i_asan.out"
diff -u "$work/i_tir.out" "$work/i_asan.out"
echo "inout under AddressSanitizer: clean"

# Methods with type parameters of their own called through an interface (docs/70 phase 4a, N0007, D908): one
# vtable slot per closed argument list, filled with the impl member `Lyric.Tir.Mono` instantiated for it.  The AST
# path has no lowering for them, so the output is the program's specified one; then the same IR under ASan.
gsrc=scripts/ci/native-via-tir/ifacegenericmethods.l
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$gsrc" -o "$work/g_tir" 2> "$work/g_census.txt" >/dev/null
cat "$work/g_census.txt"
"$work/g_tir" > "$work/g_tir.out"
printf '5\n5\nx\nx\nt\n20\n9\n' | diff -u - "$work/g_tir.out"
grep -q '^native via-TIR: 7 of 7 functions lowered from TIR' "$work/g_census.txt" || {
  echo "::error::expected every function of ifacegenericmethods.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/g_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/g_asan"
"$work/g_asan" > "$work/g_asan.out"
diff -u "$work/g_tir.out" "$work/g_asan.out"
echo "interface generic methods under AddressSanitizer: clean"

# Project builds (docs/70 phase 4a): every own package is lowered from TIR, including a call, a
# record, a union and a generic function (D533) that cross the package boundary.
pmf=scripts/ci/native-via-tir/project/lyric.toml
"$lyric_bin" build --manifest "$pmf" --target native --no-via-tir -o "$work/p_ast" >/dev/null
"$lyric_bin" build --manifest "$pmf" --target native --via-tir -o "$work/p_tir" 2> "$work/p_census.txt" >/dev/null
cat "$work/p_census.txt"
"$work/p_ast" > "$work/p_ast.out"
"$work/p_tir" > "$work/p_tir.out"
diff -u "$work/p_ast.out" "$work/p_tir.out"
printf '35\n2\n42\n9\n' | diff -u - "$work/p_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/p_census.txt" || {
  echo "::error::expected every function of the two-package project to be lowered from TIR"
  exit 1
}

# Instance naming (docs/70 phase 4a, D907): two packages declare a `Msg` of different layouts and pass
# it to one generic function.  The AST monomorphiser names both instances `hold__Msg`; the TIR
# lowering must give each its own copy, and no function may fall back.
imf=scripts/ci/native-via-tir/instnames/lyric.toml
"$lyric_bin" build --manifest "$imf" --target native --no-via-tir -o "$work/n_ast" >/dev/null
"$lyric_bin" build --manifest "$imf" --target native --via-tir -o "$work/n_tir" 2> "$work/n_census.txt" >/dev/null
cat "$work/n_census.txt"
"$work/n_tir" > "$work/n_tir.out"
printf 'text:hi\nping\nb:7:2\n' | diff -u - "$work/n_tir.out"
if grep -q '^  fallback:' "$work/n_census.txt"; then
  echo "::error::the instance-naming project has a TIR fallback"
  exit 1
fi

# Generic records, unions and functions (docs/70 phase 4a part 6): the bundle's TIR is monomorphised
# (`Lyric.Tir.Mono`, D500), the instances of `Box[Int]`, `Maybe[Int]` and `ident[Int]` take the layouts
# and names the AST path gives them, and every function lowers from TIR.  Output is the AST path's,
# and the build runs clean under AddressSanitizer.
fsrc=scripts/ci/native-via-tir/fallback.l
"$lyric_bin" build --target native --no-via-tir "$fsrc" -o "$work/f_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$fsrc" -o "$work/f_tir" 2> "$work/f_census.txt" >/dev/null
cat "$work/f_census.txt"
"$work/f_ast" > "$work/f_ast.out"
"$work/f_tir" > "$work/f_tir.out"
diff -u "$work/f_ast.out" "$work/f_tir.out"
printf '42\n5\n7\n' | diff -u - "$work/f_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/f_census.txt" || {
  echo "::error::expected every function of fallback.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback: ' "$work/f_census.txt"; then
  echo "::error::fallback.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/f_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/f_asan"
"$work/f_asan" > "$work/f_asan.out"
diff -u "$work/f_tir.out" "$work/f_asan.out"
echo "generic fallback under AddressSanitizer: clean"

# Unit parameters, locals and arguments (docs/70 phase 4a, D536).
unsrc=scripts/ci/native-via-tir/unit.l
"$lyric_bin" build --target native --no-via-tir "$unsrc" -o "$work/un_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$unsrc" -o "$work/un_tir" 2> "$work/un_census.txt" >/dev/null
cat "$work/un_census.txt"
"$work/un_ast" > "$work/un_ast.out"
"$work/un_tir" > "$work/un_tir.out"
diff -u "$work/un_ast.out" "$work/un_tir.out"
printf 'note 1\n2\nnote 7\n4\nnote 3\n1\n\nnote 2\n()\n' | diff -u - "$work/un_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/un_census.txt" || {
  echo "::error::expected every function of unit.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback: ' "$work/un_census.txt"; then
  echo "::error::unit.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/un_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/un_asan"
"$work/un_asan" > "$work/un_asan.out"
diff -u "$work/un_tir.out" "$work/un_asan.out"
echo "unit under AddressSanitizer: clean"

# `==` on records with array and Float leaves (docs/70 phase 3c, D506): elementwise arrays, NaN equal to itself.
reqsrc=scripts/ci/native-via-tir/recordeq.l
"$lyric_bin" build --target native --no-via-tir "$reqsrc" -o "$work/req_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$reqsrc" -o "$work/req_tir" 2> "$work/req_census.txt" >/dev/null
cat "$work/req_census.txt"
"$work/req_ast" > "$work/req_ast.out"
"$work/req_tir" > "$work/req_tir.out"
diff -u "$work/req_ast.out" "$work/req_tir.out"
printf 'yes\nno\nyes\nno\nyes\nno\nyes\nno\nyes\n' | diff -u - "$work/req_tir.out"
grep -q '^native via-TIR: 4 of 4 functions lowered from TIR' "$work/req_census.txt" || {
  echo "::error::expected every function of recordeq.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/req_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/req_asan"
"$work/req_asan" > "$work/req_asan.out"
diff -u "$work/req_tir.out" "$work/req_asan.out"
echo "record equality under AddressSanitizer: clean"

# Loop `invariant:` clauses (docs/70 phase 3c, D510): checked each iteration and when a loop ends normally, not
# after a `break`; the last call violates one at the exit of a `while` and panics with the managed targets' message.
lpsrc=scripts/ci/native-via-tir/loops.l
"$lyric_bin" build --target native --no-via-tir "$lpsrc" -o "$work/lp_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$lpsrc" -o "$work/lp_tir" 2> "$work/lp_census.txt" >/dev/null
cat "$work/lp_census.txt"
"$work/lp_ast" > "$work/lp_ast.out" 2> "$work/lp_ast.err" || true
"$work/lp_tir" > "$work/lp_tir.out" 2> "$work/lp_tir.err" || true
diff -u "$work/lp_ast.out" "$work/lp_tir.out"
printf '6\n6\n100\n2\n' | diff -u - "$work/lp_tir.out"
grep -q 'LoopInvariantViolated: invariant i != 3' "$work/lp_tir.err" || { echo "::error::the TIR build did not panic with the loop invariant message"; cat "$work/lp_tir.err"; exit 1; }
grep -q 'LoopInvariantViolated: invariant i != 3' "$work/lp_ast.err" || { echo "::error::the AST build did not panic with the loop invariant message"; exit 1; }
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/lp_census.txt" || {
  echo "::error::expected every function of loops.l to be lowered from TIR"
  exit 1
}
echo "loop invariants: ok"

# Range-checked distinct types (docs/70 phase 4a, D538): `T.from`, derived arithmetic and a final
# out-of-range panic with the managed targets' message.
rgsrc=scripts/ci/native-via-tir/ranged.l
"$lyric_bin" build --target native --no-via-tir "$rgsrc" -o "$work/rg_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$rgsrc" -o "$work/rg_tir" 2> "$work/rg_census.txt" >/dev/null
cat "$work/rg_census.txt"
"$work/rg_ast" > "$work/rg_ast.out" 2> "$work/rg_ast.err" || true
"$work/rg_tir" > "$work/rg_tir.out" 2> "$work/rg_tir.err" || true
diff -u "$work/rg_ast.out" "$work/rg_tir.out"
printf '1000\n750\n150\ntrue\ntrue\n5\n1\n5\nCents.tryFrom: value out of range [0, 1000]\nCents.tryFrom: value out of range [0, 1000]\nplain 7\n' | diff -u - "$work/rg_tir.out"
grep -q 'Cents.from: value out of range \[0, 1000\]' "$work/rg_tir.err" || { echo "::error::the TIR build did not panic with the range message"; cat "$work/rg_tir.err"; exit 1; }
grep -q 'Cents.from: value out of range \[0, 1000\]' "$work/rg_ast.err" || { echo "::error::the AST build did not panic with the range message"; exit 1; }
grep -q '^native via-TIR: 12 of 12 functions lowered from TIR' "$work/rg_census.txt" || {
  echo "::error::expected every function of ranged.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/rg_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/rg_asan"
"$work/rg_asan" > "$work/rg_asan.out" 2> /dev/null || true
diff -u "$work/rg_tir.out" "$work/rg_asan.out"
echo "ranged distinct types under AddressSanitizer: clean"

# `nativeAddrOf` of a String local and `NativePtr[String]` parameters (docs/70 phase 4a, D537).
spsrc=scripts/ci/native-via-tir/stringptr.l
"$lyric_bin" build --target native --no-via-tir "$spsrc" -o "$work/sp_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$spsrc" -o "$work/sp_tir" 2> "$work/sp_census.txt" >/dev/null
cat "$work/sp_census.txt"
"$work/sp_ast" > "$work/sp_ast.out"
"$work/sp_tir" > "$work/sp_tir.out"
diff -u "$work/sp_ast.out" "$work/sp_tir.out"
printf 'dflt\ntrue\nabc\n' | diff -u - "$work/sp_tir.out"
if grep -q '^  fallback: ' "$work/sp_census.txt"; then
  echo "::error::stringptr.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/sp_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/sp_asan"
"$work/sp_asan" > "$work/sp_asan.out"
diff -u "$work/sp_tir.out" "$work/sp_asan.out"
echo "string pointers under AddressSanitizer: clean"

# String methods that are one runtime call, numeric conversions and `panic`.
bsrc=scripts/ci/native-via-tir/builtins.l
"$lyric_bin" build --target native --no-via-tir "$bsrc" -o "$work/b_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$bsrc" -o "$work/b_tir" 2> "$work/b_census.txt" >/dev/null
cat "$work/b_census.txt"
"$work/b_ast" > "$work/b_ast.out" 2> "$work/b_ast.err" || true
"$work/b_tir" > "$work/b_tir.out" 2> "$work/b_tir.err" || true
diff -u "$work/b_ast.out" "$work/b_tir.out"
printf 'HELLO\ncde|fgh\nbonono\n65\ntrue\n229\n5000000000\n1\n0.75\n' | diff -u - "$work/b_tir.out"
grep -q 'bad: last' "$work/b_tir.err" || { echo "::error::the TIR build did not panic with the message"; cat "$work/b_tir.err"; exit 1; }
grep -q 'bad: last' "$work/b_ast.err" || { echo "::error::the AST build did not panic with the message"; exit 1; }
grep -q '^native via-TIR: 11 of 11 functions lowered from TIR' "$work/b_census.txt" || {
  echo "::error::expected every function of builtins.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/b_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/b_asan"
"$work/b_asan" > "$work/b_asan.out" 2>/dev/null || true
diff -u "$work/b_tir.out" "$work/b_asan.out"
echo "builtins under AddressSanitizer: clean"

# Lists and slices (docs/70 phase 4a): literals, newList, add/removeAt/clear, indexing, element
# assignment and `for` over scalar and reference elements from TIR, then under AddressSanitizer.
lsrc=scripts/ci/native-via-tir/lists.l
"$lyric_bin" build --target native --no-via-tir "$lsrc" -o "$work/l_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$lsrc" -o "$work/l_tir" 2> "$work/l_census.txt" >/dev/null
cat "$work/l_census.txt"
"$work/l_ast" > "$work/l_ast.out"
"$work/l_tir" > "$work/l_tir.out"
diff -u "$work/l_ast.out" "$work/l_tir.out"
printf '10\n14\n55\na,b,\n6\nwYz3\n0\n144\n3102111\n' | diff -u - "$work/l_tir.out"
grep -q '^native via-TIR: 11 of 11 functions lowered from TIR' "$work/l_census.txt" || {
  echo "::error::expected every function of lists.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/l_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/l_asan"
"$work/l_asan" > "$work/l_asan.out"
diff -u "$work/l_tir.out" "$work/l_asan.out"
echo "lists under AddressSanitizer: clean"

# Maps (docs/70 phase 4a): newMap, add, containsKey, remove, count, `m[k]` and `m[k] = v` from TIR,
# then under AddressSanitizer.
msrc=scripts/ci/native-via-tir/maps.l
"$lyric_bin" build --target native --no-via-tir "$msrc" -o "$work/m_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$msrc" -o "$work/m_tir" 2> "$work/m_census.txt" >/dev/null
cat "$work/m_census.txt"
"$work/m_ast" > "$work/m_ast.out"
"$work/m_tir" > "$work/m_tir.out"
diff -u "$work/m_ast.out" "$work/m_tir.out"
printf '3213\ntwo:20\nthree:30\nnone\n2\n' | diff -u - "$work/m_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/m_census.txt" || {
  echo "::error::expected every function of maps.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/m_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/m_asan"
"$work/m_asan" > "$work/m_asan.out"
diff -u "$work/m_tir.out" "$work/m_asan.out"
echo "maps under AddressSanitizer: clean"

# Async functions (docs/70 phase 4a): coroutines with task completion and retained parameters, calls
# that await in place, `spawn` in a `scope` with `await` on the handle, from TIR, then the same IR
# under AddressSanitizer.
asrc=scripts/ci/native-via-tir/async.l
"$lyric_bin" build --target native --no-via-tir "$asrc" -o "$work/a_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$asrc" -o "$work/a_tir" 2> "$work/a_census.txt" >/dev/null
cat "$work/a_census.txt"
"$work/a_ast" > "$work/a_ast.out"
"$work/a_tir" > "$work/a_tir.out"
diff -u "$work/a_ast.out" "$work/a_tir.out"
printf '42\n42\nhello ann!\nnote a\n333\n7\n' | diff -u - "$work/a_tir.out"
grep -q '^native via-TIR: 9 of 9 functions lowered from TIR' "$work/a_census.txt" || {
  echo "::error::expected every function of async.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/a_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/a_asan"
"$work/a_asan" > "$work/a_asan.out"
diff -u "$work/a_tir.out" "$work/a_asan.out"
echo "async under AddressSanitizer: clean"

# Interfaces (docs/70 phase 4a): a heap record used as an interface and calls through the box,
# from TIR, then under AddressSanitizer.  The impl methods lower too, and so does `pick`, whose branches
# are converted to the interface (D483): 10 of 10 lower.
isrc=scripts/ci/native-via-tir/ifaces.l
"$lyric_bin" build --target native --no-via-tir "$isrc" -o "$work/i_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$isrc" -o "$work/i_tir" 2> "$work/i_census.txt" >/dev/null
cat "$work/i_census.txt"
"$work/i_ast" > "$work/i_ast.out"
"$work/i_tir" > "$work/i_tir.out"
diff -u "$work/i_ast.out" "$work/i_tir.out"
printf 'rect r=6/18\nsquare 4=16/48\nrect big=20/60\nsquare 6=36/108\n24\n' | diff -u - "$work/i_tir.out"
grep -q '^native via-TIR: 10 of 10 functions lowered from TIR' "$work/i_census.txt" || {
  echo "::error::expected every function of ifaces.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/i_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/i_asan"
"$work/i_asan" > "$work/i_asan.out"
diff -u "$work/i_tir.out" "$work/i_asan.out"
echo "interfaces under AddressSanitizer: clean"

# Methods declared in a record's body (docs/70 phase 4a): the receiver is the first parameter and
# direct calls lower from TIR too, then under AddressSanitizer.
mesrc=scripts/ci/native-via-tir/methods.l
"$lyric_bin" build --target native --no-via-tir "$mesrc" -o "$work/me_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$mesrc" -o "$work/me_tir" 2> "$work/me_census.txt" >/dev/null
cat "$work/me_census.txt"
"$work/me_ast" > "$work/me_ast.out"
"$work/me_tir" > "$work/me_tir.out"
diff -u "$work/me_ast.out" "$work/me_tir.out"
printf '5\nc=5\n13\nc=7\n5\n20\n' | diff -u - "$work/me_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/me_census.txt" || {
  echo "::error::expected every function of methods.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/me_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/me_asan"
"$work/me_asan" > "$work/me_asan.out"
diff -u "$work/me_tir.out" "$work/me_asan.out"
echo "methods under AddressSanitizer: clean"

# Protected types (docs/70 phase 4a): an entry's or function's body reads and writes the object's
# fields and `main` constructs the object (with its mutex) from TIR (the lock stays in the AST path's
# wrapper; a `when:` barrier is covered by llvm_project_self_test.l and protected_byref_self_test.l),
# then under AddressSanitizer.
prsrc=scripts/ci/native-via-tir/protected.l
"$lyric_bin" build --target native --no-via-tir "$prsrc" -o "$work/pr_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$prsrc" -o "$work/pr_tir" 2> "$work/pr_census.txt" >/dev/null
cat "$work/pr_census.txt"
"$work/pr_ast" > "$work/pr_ast.out"
"$work/pr_tir" > "$work/pr_tir.out"
diff -u "$work/pr_ast.out" "$work/pr_tir.out"
printf '3\n7\ntotal\ntotal=7\n7\n50\n' | diff -u - "$work/pr_tir.out"
grep -q '^native via-TIR: 7 of 7 functions lowered from TIR' "$work/pr_census.txt" || {
  echo "::error::expected every function of protected.l (the five bodies, seed and the constructing main) to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/pr_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/pr_asan"
"$work/pr_asan" > "$work/pr_asan.out"
diff -u "$work/pr_tir.out" "$work/pr_asan.out"
echo "protected types under AddressSanitizer: clean"

# By-value elements and compound element assignment (docs/70 phase 4a): a by-value record in a list
# or map is a counted box copied in and out, `xs[i] += v` and `m[k] += v`, and the `mapKeys` and
# `mapValues` snapshots, from TIR, then under AddressSanitizer (a leaked or doubly released box
# fails the run).
esrc=scripts/ci/native-via-tir/elems.l
"$lyric_bin" build --target native --no-via-tir "$esrc" -o "$work/e_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$esrc" -o "$work/e_tir" 2> "$work/e_census.txt" >/dev/null
cat "$work/e_census.txt"
"$work/e_ast" > "$work/e_ast.out"
"$work/e_tir" > "$work/e_tir.out"
diff -u "$work/e_ast.out" "$work/e_tir.out"
printf '37\n4\n27\n32\nonly4\na!b!c!vxxx\n' | diff -u - "$work/e_tir.out"
grep -q '^native via-TIR: 8 of 8 functions lowered from TIR' "$work/e_census.txt" || {
  echo "::error::expected every function of elems.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/e_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/e_asan"
"$work/e_asan" > "$work/e_asan.out"
diff -u "$work/e_tir.out" "$work/e_asan.out"
echo "by-value elements under AddressSanitizer: clean"

# Record patterns (docs/70 phase 4a): `match` arms and destructuring `val` on a by-value and a heap
# record lowered from TIR, then under AddressSanitizer.  The AST lowering has no record patterns, so
# there is no plain build to compare with: the output is the specified one.
rpsrc=scripts/ci/native-via-tir/recpat.l
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$rpsrc" -o "$work/rp_tir" 2> "$work/rp_census.txt" >/dev/null
cat "$work/rp_census.txt"
"$work/rp_tir" > "$work/rp_tir.out"
printf '7\n300\n7\nR4\nleaf!\nleaf2\n42\n8\n' | diff -u - "$work/rp_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/rp_census.txt" || {
  echo "::error::expected every function of recpat.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/rp_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/rp_asan"
"$work/rp_asan" > "$work/rp_asan.out"
diff -u "$work/rp_tir.out" "$work/rp_asan.out"
echo "record patterns under AddressSanitizer: clean"

# Arrays of references (docs/70 phase 4a): a counted list on native, copied at a store (`XArrayCopy`),
# zero filled (`XZeroValue`), indexed with the array's own bounds check, from TIR, then under
# AddressSanitizer (a leaked or doubly released element or list fails the run).
arsrc=scripts/ci/native-via-tir/arrayrefs.l
"$lyric_bin" build --target native --no-via-tir "$arsrc" -o "$work/arr_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$arsrc" -o "$work/arr_tir" 2> "$work/arr_census.txt" >/dev/null
cat "$work/arr_census.txt"
"$work/arr_ast" > "$work/arr_ast.out"
"$work/arr_tir" > "$work/arr_tir.out"
diff -u "$work/arr_ast.out" "$work/arr_tir.out"
printf 'x,yy,xyy,\npZ2\n9\nab!\n' | diff -u - "$work/arr_tir.out"
if grep -q '^  fallback:' "$work/arr_census.txt"; then
  echo "::error::arrayrefs.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/arr_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/arr_asan"
"$work/arr_asan" > "$work/arr_asan.out"
diff -u "$work/arr_tir.out" "$work/arr_asan.out"
echo "arrays of references under AddressSanitizer: clean"

# Inline arrays (docs/70 phase 4a): element reads and writes through the element's address,
# compound assignment, nested arrays, arrays in by-value and heap records, `for`, `.length` and an
# array of by-value records from TIR; an out-of-range index panics with the AST path's message.
arrsrc=scripts/ci/native-via-tir/arrays.l
"$lyric_bin" build --target native --no-via-tir "$arrsrc" -o "$work/ar_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$arrsrc" -o "$work/ar_tir" 2> "$work/ar_census.txt" >/dev/null
cat "$work/ar_census.txt"
"$work/ar_ast" > "$work/ar_ast.out"
"$work/ar_tir" > "$work/ar_tir.out"
diff -u "$work/ar_ast.out" "$work/ar_tir.out"
printf '14\n9\n3\n2\n21\n10\n5\n21\n9\n77\n11\n72\n13\n' | diff -u - "$work/ar_tir.out"
if grep -q '^  fallback:' "$work/ar_census.txt"; then
  echo "::error::arrays.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/ar_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/ar_asan"
"$work/ar_asan" > "$work/ar_asan.out"
diff -u "$work/ar_tir.out" "$work/ar_asan.out"
echo "arrays under AddressSanitizer: clean"
cat > "$work/oob.l" <<'LYRICSRC'
package OobViaTir

func get(a: in array[3, Int], i: in Int): Int {
  a[i]
}

func main(): Unit {
  println(toString(get([1, 2, 3], 2)))
  println(toString(get([1, 2, 3], 3)))
}
LYRICSRC
"$lyric_bin" build --target native --no-via-tir "$work/oob.l" -o "$work/oob_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$work/oob.l" -o "$work/oob_tir" 2> "$work/oob_census.txt" >/dev/null
if grep -q '^  fallback:' "$work/oob_census.txt"; then
  cat "$work/oob_census.txt"
  echo "::error::the out-of-range program has a TIR fallback"
  exit 1
fi
for which in ast tir; do
  if "$work/oob_$which" > "$work/oob_$which.out" 2> "$work/oob_$which.err"; then
    echo "::error::the $which build did not panic on an out-of-range index"
    exit 1
  fi
  grep -q 'index 3 out of range for array\[3\]' "$work/oob_$which.err" || {
    echo "::error::the $which panic lacks the index message"
    cat "$work/oob_$which.err"
    exit 1
  }
done
diff -u "$work/oob_ast.out" "$work/oob_tir.out"
echo "arrays: ok"

# Numeric conversions and bitwise methods (docs/70 phase 4a, D532): the conversion family, the checked
# `toNat` and `toChar`, a `Float` receiver and `.and/.or/.xor/.shl/.shr` from TIR, then under
# AddressSanitizer; a negative `toNat` and a surrogate `toChar` panic with the AST path's message.
numsrc=scripts/ci/native-via-tir/numeric.l
"$lyric_bin" build --target native --no-via-tir "$numsrc" -o "$work/nu_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$numsrc" -o "$work/nu_tir" 2> "$work/nu_census.txt" >/dev/null
cat "$work/nu_census.txt"
"$work/nu_ast" > "$work/nu_ast.out"
"$work/nu_tir" > "$work/nu_tir.out"
diff -u "$work/nu_ast.out" "$work/nu_tir.out"
printf '99999998461.75\n252\n1705033304\n12\n198\n3900151661\n-8\n' | diff -u - "$work/nu_tir.out"
if grep -q '^  fallback:' "$work/nu_census.txt"; then
  echo "::error::numeric.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/nu_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/nu_asan"
"$work/nu_asan" > "$work/nu_asan.out"
diff -u "$work/nu_tir.out" "$work/nu_asan.out"
echo "numeric under AddressSanitizer: clean"
for case in 'Int:(0 - 5).toNat()' 'Char:(55296).toChar()'; do
  cname=${case%%:*}
  cexpr=${case#*:}
  cat > "$work/numpanic_$cname.l" <<LYRICSRC
package NumPanicViaTir

func main(): Unit {
  println(toString($cexpr))
}
LYRICSRC
  "$lyric_bin" build --target native --no-via-tir "$work/numpanic_$cname.l" -o "$work/np_ast" >/dev/null
  "$lyric_bin" build --target native --via-tir "$work/numpanic_$cname.l" -o "$work/np_tir" 2> "$work/np_census.txt" >/dev/null
  if grep -q '^  fallback:' "$work/np_census.txt"; then
    cat "$work/np_census.txt"
    echo "::error::the $cname panic program has a TIR fallback"
    exit 1
  fi
  for which in ast tir; do
    if "$work/np_$which" > /dev/null 2> "$work/np_$which.err"; then
      echo "::error::the $which build of the $cname conversion did not panic"
      exit 1
    fi
  done
  grep -o 'to[A-Za-z]*: .*' "$work/np_ast.err" | head -1 > "$work/np_ast.msg"
  grep -o 'to[A-Za-z]*: .*' "$work/np_tir.err" | head -1 > "$work/np_tir.msg"
  test -s "$work/np_tir.msg" || { echo "::error::no panic message for $cname"; cat "$work/np_tir.err"; exit 1; }
  diff -u "$work/np_ast.msg" "$work/np_tir.msg"
done
echo "numeric: ok"

# Contract clauses and `?` (docs/70 phase 4a part 6, D502, D503): lowered on TIR before monomorphisation,
# every function from TIR, the same output, and the same panic message when a clause is violated.
csrc=scripts/ci/native-via-tir/contracts.l
"$lyric_bin" build --target native --no-via-tir "$csrc" -o "$work/c_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$csrc" -o "$work/c_tir" 2> "$work/c_census.txt" >/dev/null
cat "$work/c_census.txt"
"$work/c_ast" > "$work/c_ast.out"
"$work/c_tir" > "$work/c_tir.out"
diff -u "$work/c_ast.out" "$work/c_tir.out"
printf '5\n10\n0\n4\n14\nbad\n3\nnone\n' | diff -u - "$work/c_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/c_census.txt" || {
  echo "::error::expected every function of contracts.l to be lowered from TIR"
  exit 1
}
sed -e 's|^func main(): Unit {|func main(): Unit {\n  println(toString(half(0 - 1)))|' "$csrc" > "$work/contracts_violated.l"
"$lyric_bin" build --target native --no-via-tir "$work/contracts_violated.l" -o "$work/cv_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$work/contracts_violated.l" -o "$work/cv_tir" 2> "$work/cv_census.txt" >/dev/null
if grep -q '^  fallback:' "$work/cv_census.txt"; then
  cat "$work/cv_census.txt"
  echo "::error::the violated-contract program has a TIR fallback"
  exit 1
fi
for which in ast tir; do
  if "$work/cv_$which" > /dev/null 2> "$work/cv_$which.err"; then
    echo "::error::the $which build did not panic on a violated precondition"
    exit 1
  fi
done
grep -o 'PreconditionViolated: .*' "$work/cv_ast.err" | head -1 > "$work/cv_ast.msg"
grep -o 'PreconditionViolated: .*' "$work/cv_tir.err" | head -1 > "$work/cv_tir.msg"
test -s "$work/cv_tir.msg" || { echo "::error::no precondition message"; cat "$work/cv_tir.err"; exit 1; }
diff -u "$work/cv_ast.msg" "$work/cv_tir.msg"
echo "contracts: ok"

# The clauses an `impl` member inherits from its interface (docs/70 phase 3c, D1032): lowered from TIR, the same
# output, and the same panic message as the AST path (which names the member by its target type) when an inherited
# clause is violated.
isrc=scripts/ci/native-via-tir/ifacecontracts.l
"$lyric_bin" build --target native --no-via-tir "$isrc" -o "$work/i_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$isrc" -o "$work/i_tir" 2> "$work/i_census.txt" >/dev/null
cat "$work/i_census.txt"
"$work/i_ast" > "$work/i_ast.out"
"$work/i_tir" > "$work/i_tir.out"
diff -u "$work/i_ast.out" "$work/i_tir.out"
printf '5\n3\n' | diff -u - "$work/i_tir.out"
grep -q '^native via-TIR: 3 of 3 functions lowered from TIR' "$work/i_census.txt" || {
  echo "::error::expected every function of ifacecontracts.l to be lowered from TIR"
  exit 1
}
sed -e 's|^  println(toString(through(p, 10, 2)))|  println(toString(through(p, 10, 0)))|' "$isrc" > "$work/ifacecontracts_violated.l"
"$lyric_bin" build --target native --no-via-tir "$work/ifacecontracts_violated.l" -o "$work/iv_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$work/ifacecontracts_violated.l" -o "$work/iv_tir" 2> "$work/iv_census.txt" >/dev/null
if grep -q '^  fallback:' "$work/iv_census.txt"; then
  cat "$work/iv_census.txt"
  echo "::error::the violated inherited-clause program has a TIR fallback"
  exit 1
fi
for which in ast tir; do
  if "$work/iv_$which" > /dev/null 2> "$work/iv_$which.err"; then
    echo "::error::the $which build did not panic on a violated inherited precondition"
    exit 1
  fi
done
grep -o 'PreconditionViolated: .*' "$work/iv_ast.err" | head -1 > "$work/iv_ast.msg"
grep -o 'PreconditionViolated: .*' "$work/iv_tir.err" | head -1 > "$work/iv_tir.msg"
test -s "$work/iv_tir.msg" || { echo "::error::no inherited precondition message"; cat "$work/iv_tir.err"; exit 1; }
diff -u "$work/iv_ast.msg" "$work/iv_tir.msg"
echo "interface contracts: ok"

# Structural `toString` (docs/70 phase 3c, D1034): the rendering functions the type checker synthesises are ordinary typed
# functions in the TIR, so every function lowers from TIR and the output is the AST path's.
ssrc=scripts/ci/native-via-tir/structtostring.l
"$lyric_bin" build --target native --no-via-tir "$ssrc" -o "$work/ss_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$ssrc" -o "$work/ss_tir" 2> "$work/ss_census.txt" >/dev/null
cat "$work/ss_census.txt"
"$work/ss_ast" > "$work/ss_ast.out"
"$work/ss_tir" > "$work/ss_tir.out"
diff -u "$work/ss_ast.out" "$work/ss_tir.out"
printf 'p=Point(x = 1, name = a)\nCircle(r = 1.5)\nPair(a = 1, b = 2)\nNothing\nGreen\n[1, 2]\nBox(v = Point(x = 1, name = a))\nc=Red\n' | diff -u - "$work/ss_tir.out"
grep -q '^native via-TIR: 7 of 7 functions lowered from TIR' "$work/ss_census.txt" || {
  echo "::error::expected every function of structtostring.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback:' "$work/ss_census.txt"; then
  echo "::error::structtostring.l has a TIR fallback"
  exit 1
fi
echo "structural toString: ok"

# Structural `toString` of a generic function's instance (docs/70 phase 3c, D1093): `showIt[T]` at a record, `List[Int]`,
# `Option[Int]`, a tuple and an `Int` takes the checker's renderers, so every function lowers from TIR.
gsrc=scripts/ci/native-via-tir/structtostring_generic.l
"$lyric_bin" build --target native --no-via-tir "$gsrc" -o "$work/sg_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$gsrc" -o "$work/sg_tir" 2> "$work/sg_census.txt" >/dev/null
cat "$work/sg_census.txt"
"$work/sg_ast" > "$work/sg_ast.out"
"$work/sg_tir" > "$work/sg_tir.out"
diff -u "$work/sg_ast.out" "$work/sg_tir.out"
printf 'P(x = 1, y = 2)\n[1, 2]\nSome(value = 1)\n5\n(1, a)\n<P(x = 3, y = 4)|P(x = 3, y = 4)>\n' | diff -u - "$work/sg_tir.out"
grep -q '^native via-TIR: 11 of 11 functions lowered from TIR' "$work/sg_census.txt" || {
  echo "::error::expected every function of structtostring_generic.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback:' "$work/sg_census.txt"; then
  echo "::error::structtostring_generic.l has a TIR fallback"
  exit 1
fi
echo "structural toString of an instance: ok"

# Covariant conversions (docs/70 phase 3c, D1037): a `List[English]` where a `List[Greeter]` is declared and a recursive
# `Tree[English]` where a `Tree[Greeter]` is go through the conversion functions the checker synthesises, which the TIR
# carries as ordinary typed functions: every function from TIR, the AST path's output.
cvsrc=scripts/ci/native-via-tir/covariant.l
"$lyric_bin" build --target native --no-via-tir "$cvsrc" -o "$work/cv2_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$cvsrc" -o "$work/cv2_tir" 2> "$work/cv2_census.txt" >/dev/null
cat "$work/cv2_census.txt"
"$work/cv2_ast" > "$work/cv2_ast.out"
"$work/cv2_tir" > "$work/cv2_tir.out"
diff -u "$work/cv2_ast.out" "$work/cv2_tir.out"
printf 'hello 1\nhello 2\nhello 3,hello 4\n' | diff -u - "$work/cv2_tir.out"
grep -q '^native via-TIR: 7 of 7 functions lowered from TIR' "$work/cv2_census.txt" || {
  echo "::error::expected every function of covariant.l to be lowered from TIR"
  exit 1
}
if grep -q '^  fallback:' "$work/cv2_census.txt"; then
  echo "::error::covariant.l has a TIR fallback"
  exit 1
fi
echo "covariant conversions: ok"

# `List.set`, wrapping integer methods and `default()` (docs/70 phase 4a part 8, D855): every function from TIR, the
# same output.
wsrc=scripts/ci/native-via-tir/wrapping.l
"$lyric_bin" build --target native --no-via-tir "$wsrc" -o "$work/w_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$wsrc" -o "$work/w_tir" 2> "$work/w_census.txt" >/dev/null
cat "$work/w_census.txt"
"$work/w_ast" > "$work/w_ast.out"
"$work/w_tir" > "$work/w_tir.out"
diff -u "$work/w_ast.out" "$work/w_tir.out"
printf '9\n10\n-2147483648\n-2\n-2147483648\n0\n2147483647\n94\nxy\nxyb\ntrue\n' | diff -u - "$work/w_tir.out"
grep -q '^native via-TIR: 10 of 10 functions lowered from TIR' "$work/w_census.txt" || {
  echo "::error::expected every function of wrapping.l to be lowered from TIR"
  exit 1
}
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$wsrc" -o "$work/w_keep" >/dev/null 2>&1
make -C lyric-rt BUILD=build-asan-tir CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=address" CC=clang build-asan-tir/lyric_rt.a
clang -O1 -g -fsanitize=address -Wno-override-module "$work/w_keep.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/w_asan"
"$work/w_asan" > "$work/w_asan.out"
diff -u "$work/w_tir.out" "$work/w_asan.out"
echo "wrapping: ok"

# Records with `invariant:` clauses (docs/70 phase 4a part 8, D854): constructions, `.copy`, a public function's
# result and a public method's self check all lower from TIR (D512), the same output.  A violated invariant
# panics with the same message on both paths.
isrc=scripts/ci/native-via-tir/invariants.l
"$lyric_bin" build --target native --no-via-tir "$isrc" -o "$work/i_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$isrc" -o "$work/i_tir" 2> "$work/i_census.txt" >/dev/null
cat "$work/i_census.txt"
"$work/i_ast" > "$work/i_ast.out"
"$work/i_tir" > "$work/i_tir.out"
diff -u "$work/i_ast.out" "$work/i_tir.out"
printf '9\n6\n7\n' | diff -u - "$work/i_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/i_census.txt" || {
  echo "::error::expected every function of invariants.l to be lowered from TIR"
  exit 1
}
sed -e 's|^func main(): Unit {|func main(): Unit {\n  println(toString(make(5, 1).hi))|' "$isrc" > "$work/invariants_violated.l"
"$lyric_bin" build --target native --no-via-tir "$work/invariants_violated.l" -o "$work/iv_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$work/invariants_violated.l" -o "$work/iv_tir" >/dev/null 2>&1
for which in ast tir; do
  if "$work/iv_$which" > /dev/null 2> "$work/iv_$which.err"; then
    echo "::error::the $which build did not panic on a violated invariant"
    exit 1
  fi
  grep -o 'InvariantViolated: .*' "$work/iv_$which.err" | head -1 > "$work/iv_$which.msg"
done
test -s "$work/iv_tir.msg" || { echo "::error::no invariant message"; cat "$work/iv_tir.err"; exit 1; }
diff -u "$work/iv_ast.msg" "$work/iv_tir.msg"
echo "invariants: ok"

# Generic functions of one name that differ in their defaults (docs/70 phase 3c, #9431): each instance takes the
# AST path's overload-qualified name, so every call runs its own declaration's body.
osrc=scripts/ci/native-via-tir/overloads.l
"$lyric_bin" build --target native "$osrc" -o "$work/ov_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$osrc" -o "$work/ov_tir" 2> "$work/ov_census.txt" >/dev/null
"$work/ov_ast" > "$work/ov_ast.out"
"$work/ov_tir" > "$work/ov_tir.out"
diff -u "$work/ov_ast.out" "$work/ov_tir.out"
printf '100\n300\n7\n' | diff -u - "$work/ov_tir.out"
echo "overloads: ok"

# The same overloads with a non-generic function of the name declared first (#9431, #9444): the AST path cannot compile
# the set (N0007), so the TIR build is checked against a fixed output and every function must lower from TIR.
msrc=scripts/ci/native-via-tir/overloads_mixed.l
"$lyric_bin" build --target native --via-tir "$msrc" -o "$work/ovm_tir" 2> "$work/ovm_census.txt" >/dev/null
"$work/ovm_tir" > "$work/ovm_tir.out"
printf '100\n300\n7\n77\n' | diff -u - "$work/ovm_tir.out"
if grep -q '^  fallback:' "$work/ovm_census.txt"; then
  echo "::error::overloads_mixed.l has a TIR fallback"
  cat "$work/ovm_census.txt"
  exit 1
fi
echo "overloads (mixed): ok"

# A `pub` function that writes an `inout` parameter of an invariant type (docs/70 phase 3c, D507) and a protected
# type's invariant (D509): the same output on both paths, and a violation panics with the same message.
for case in boundary protectedinv; do
  csrc=scripts/ci/native-via-tir/$case.l
  "$lyric_bin" build --target native "$csrc" -o "$work/${case}_ast" >/dev/null
  "$lyric_bin" build --target native --via-tir "$csrc" -o "$work/${case}_tir" 2> "$work/${case}_census.txt" >/dev/null
  "$work/${case}_ast" > "$work/${case}_ast.out"
  "$work/${case}_tir" > "$work/${case}_tir.out"
  diff -u "$work/${case}_ast.out" "$work/${case}_tir.out"
done
printf '7\n5\n' | diff -u - "$work/boundary_tir.out"
printf '5\n3\n' | diff -u - "$work/protectedinv_tir.out"
sed -e 's|^  shrink(s, 2)|  shrink(s, 9)|' scripts/ci/native-via-tir/boundary.l > "$work/boundary_violated.l"
sed -e 's|g.lower(2)|g.lower(9)|' scripts/ci/native-via-tir/protectedinv.l > "$work/protectedinv_violated.l"
for case in boundary protectedinv; do
  "$lyric_bin" build --target native "$work/${case}_violated.l" -o "$work/${case}v_ast" >/dev/null
  "$lyric_bin" build --target native --via-tir "$work/${case}_violated.l" -o "$work/${case}v_tir" >/dev/null 2>&1
  for which in ast tir; do
    if "$work/${case}v_$which" > /dev/null 2> "$work/${case}v_$which.err"; then
      echo "::error::the $which build of $case did not panic on a violated invariant"
      exit 1
    fi
    grep -o 'InvariantViolated: .*' "$work/${case}v_$which.err" | head -1 > "$work/${case}v_$which.msg"
  done
  test -s "$work/${case}v_tir.msg" || { echo "::error::no invariant message for $case"; cat "$work/${case}v_tir.err"; exit 1; }
  diff -u "$work/${case}v_ast.msg" "$work/${case}v_tir.msg"
done
echo "boundary and protected invariants: ok"

# A record with `invariant:` clauses declared in a bundled package (docs/70 phase 4a part 8, D856): its construction
# checker has no AST copy and is lowered from TIR on the first call that names it.  The same output as the AST path,
# every function from TIR, and a violated invariant panics.
ssrc=scripts/ci/native-via-tir/stdinvariants.l
"$lyric_bin" build --target native --no-via-tir "$ssrc" -o "$work/si_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$ssrc" -o "$work/si_tir" 2> "$work/si_census.txt" >/dev/null
cat "$work/si_census.txt"
"$work/si_ast" > "$work/si_ast.out"
"$work/si_tir" > "$work/si_tir.out"
diff -u "$work/si_ast.out" "$work/si_tir.out"
printf '100\n7\n' | diff -u - "$work/si_tir.out"
if grep -q '^  fallback:' "$work/si_census.txt"; then
  echo "::error::stdinvariants.l has a TIR fallback"
  exit 1
fi
sed -e 's|maxSize = 7)|maxSize = 7)\n  println(toString(sizeOf(DynamicTable(entries = e, size = 9, maxSize = 7))))|' "$ssrc" > "$work/stdinvariants_violated.l"
"$lyric_bin" build --target native --via-tir "$work/stdinvariants_violated.l" -o "$work/siv_tir" >/dev/null 2>&1
if "$work/siv_tir" > /dev/null 2> "$work/siv_tir.err"; then
  echo "::error::the TIR build did not panic on a violated bundled-package invariant"
  exit 1
fi
grep -q 'InvariantViolated: Std.HttpEngine.Hpack.DynamicTable' "$work/siv_tir.err" || { echo "::error::no invariant message"; cat "$work/siv_tir.err"; exit 1; }
echo "std invariants: ok"

# An opaque type wrapping a raw handle (`@nativeDtor`, docs/70 phase 4a part 8, D856): every function from TIR, the
# same exit status, and no leak, double release or release in the wrong order under AddressSanitizer.
dsrc=scripts/ci/native-via-tir/nativedtor.l
"$lyric_bin" build --target native --no-via-tir "$dsrc" -o "$work/d_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$dsrc" -o "$work/d_tir" 2> "$work/d_census.txt" >/dev/null
cat "$work/d_census.txt"
"$work/d_ast"
"$work/d_tir"
if grep -q '^  fallback:' "$work/d_census.txt"; then
  echo "::error::nativedtor.l has a TIR fallback"
  exit 1
fi
make -C lyric-rt BUILD=build-asan-tir CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=address" CC=clang build-asan-tir/lyric_rt.a
clang -O1 -g -fsanitize=address -Wno-override-module "$work/d_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/d_asan"
"$work/d_asan"
echo "nativedtor under AddressSanitizer: clean"

# `mapGet` and `mapSize` (docs/70 phase 4a part 8, D857): every function from TIR, the same output, then under
# AddressSanitizer (the `Some` retains the stored reference value).
msrc=scripts/ci/native-via-tir/mapget.l
"$lyric_bin" build --target native --no-via-tir "$msrc" -o "$work/m_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$msrc" -o "$work/m_tir" 2> "$work/m_census.txt" >/dev/null
cat "$work/m_census.txt"
"$work/m_ast" > "$work/m_ast.out"
"$work/m_tir" > "$work/m_tir.out"
diff -u "$work/m_ast.out" "$work/m_tir.out"
printf 'one!\nnone\n2\n7\n-1\n' | diff -u - "$work/m_tir.out"
if grep -q '^  fallback:' "$work/m_census.txt"; then
  echo "::error::mapget.l has a TIR fallback"
  exit 1
fi
make -C lyric-rt BUILD=build-asan-tir CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=address" CC=clang build-asan-tir/lyric_rt.a
clang -O1 -g -fsanitize=address -Wno-override-module "$work/m_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/m_asan"
"$work/m_asan" > "$work/m_asan.out"
diff -u "$work/m_tir.out" "$work/m_asan.out"
echo "mapget under AddressSanitizer: clean"

# A closure as a C callback (docs/70 phase 4a, D877): the start routine of `pthread_create` is a trampoline built from
# TIR, the closure rides along as the userdata pointer; every function from TIR, the same output as the AST path, then
# under AddressSanitizer (the thread allocates the string the main thread frees).
cbsrc=scripts/ci/native-via-tir/callbacks.l
"$lyric_bin" build --target native --no-via-tir "$cbsrc" -o "$work/cb_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$cbsrc" -o "$work/cb_tir" 2> "$work/cb_census.txt" >/dev/null
cat "$work/cb_census.txt"
"$work/cb_ast" > "$work/cb_ast.out"
"$work/cb_tir" > "$work/cb_tir.out"
diff -u "$work/cb_ast.out" "$work/cb_tir.out"
printf '17\n0\n10\n' | diff -u - "$work/cb_tir.out"
if grep -q '^  fallback:' "$work/cb_census.txt"; then
  echo "::error::callbacks.l has a TIR fallback"
  exit 1
fi
make -C lyric-rt BUILD=build-asan-tir CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=address" CC=clang build-asan-tir/lyric_rt.a
clang -O1 -g -fsanitize=address -Wno-override-module "$work/cb_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/cb_asan"
"$work/cb_asan" > "$work/cb_asan.out"
diff -u "$work/cb_tir.out" "$work/cb_asan.out"
echo "callbacks under AddressSanitizer: clean"

# `==` and `!=` on unions (docs/70 phase 4a, D892): through the synthesised `<union>.eq` the AST path uses; every function from
# TIR, the same output as the AST path, then under AddressSanitizer (a heap union holds a `String`).
uesrc=scripts/ci/native-via-tir/unioneq.l
"$lyric_bin" build --target native --no-via-tir "$uesrc" -o "$work/ue_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$uesrc" -o "$work/ue_tir" 2> "$work/ue_census.txt" >/dev/null
cat "$work/ue_census.txt"
"$work/ue_ast" > "$work/ue_ast.out"
"$work/ue_tir" > "$work/ue_tir.out"
diff -u "$work/ue_ast.out" "$work/ue_tir.out"
printf 'true\nfalse\ntrue\nfalse\ntrue\nfalse\nfalse\ntrue\nfalse\ntrue\n' | diff -u - "$work/ue_tir.out"
if grep -q '^  fallback:' "$work/ue_census.txt"; then
  echo "::error::unioneq.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/ue_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/ue_asan"
"$work/ue_asan" > "$work/ue_asan.out"
diff -u "$work/ue_tir.out" "$work/ue_asan.out"
echo "union equality under AddressSanitizer: clean"

# A call of an `async` interface method (docs/70 phase 4a, D893): the vtable slot returns the task, awaited at the call from a
# synchronous function and from a coroutine; every function from TIR, the same output as the AST path, then under AddressSanitizer.
aisrc=scripts/ci/native-via-tir/asynciface.l
"$lyric_bin" build --target native --no-via-tir "$aisrc" -o "$work/ai_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$aisrc" -o "$work/ai_tir" 2> "$work/ai_census.txt" >/dev/null
cat "$work/ai_census.txt"
"$work/ai_ast" > "$work/ai_ast.out"
"$work/ai_tir" > "$work/ai_tir.out"
diff -u "$work/ai_ast.out" "$work/ai_tir.out"
printf 'hi a\nnote c\nhi b42\n' | diff -u - "$work/ai_tir.out"
if grep -q '^  fallback:' "$work/ai_census.txt"; then
  echo "::error::asynciface.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/ai_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/ai_asan"
"$work/ai_asan" > "$work/ai_asan.out"
diff -u "$work/ai_tir.out" "$work/ai_asan.out"
echo "async interface methods under AddressSanitizer: clean"

# `defer` inside a coroutine (docs/70 phase 4a, D894): the blocks run in reverse order at the fall-off, an early `return` and a
# `break`, a block that awaits does so at each exit; every function from TIR, the same output as the AST path, then under AddressSanitizer.
dasrc=scripts/ci/native-via-tir/deferasync.l
"$lyric_bin" build --target native --no-via-tir "$dasrc" -o "$work/da_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$dasrc" -o "$work/da_tir" 2> "$work/da_census.txt" >/dev/null
cat "$work/da_census.txt"
"$work/da_ast" > "$work/da_ast.out"
"$work/da_tir" > "$work/da_tir.out"
diff -u "$work/da_ast.out" "$work/da_tir.out"
printf 'body\nd2\nd1\n10\nearly sx\nflagged\nearly sx\nplain\ntick body\ntick deferred\nafter 1\n2\n3\nunit body\nunit done\n' | diff -u - "$work/da_tir.out"
if grep -q '^  fallback:' "$work/da_census.txt"; then
  echo "::error::deferasync.l has a TIR fallback"
  exit 1
fi
clang -O1 -g -fsanitize=address -Wno-override-module "$work/da_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/da_asan"
"$work/da_asan" > "$work/da_asan.out"
diff -u "$work/da_tir.out" "$work/da_asan.out"
echo "defer in a coroutine under AddressSanitizer: clean"

# Constructs the TIR lowering kept on the AST path (docs/70 phase 4a, D859): the same output as the AST build, and
# each one that lowers from TIR now (D874, D876, D904) is checked not to fall back, so a regression fails here.
ksrc=scripts/ci/native-via-tir/keptast.l
"$lyric_bin" build --target native --no-via-tir "$ksrc" -o "$work/k_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$ksrc" -o "$work/k_tir" 2> "$work/k_census.txt" >/dev/null
cat "$work/k_census.txt"
"$work/k_ast" > "$work/k_ast.out"
"$work/k_tir" > "$work/k_tir.out"
diff -u "$work/k_ast.out" "$work/k_tir.out"
printf 'Green\nBlue\ntrue\nfalse\ntrue\ntrue\ntrue\ntrue\n[]\n5\n' | diff -u - "$work/k_tir.out"
for reason in 'the zero value of String' 'toString of an enum' 'an operator on the aggregate'; do
  grep -q "^  fallback: $reason" "$work/k_census.txt" && {
    echo "::error::keptast.l: '$reason' fell back to the AST path"
    exit 1
  }
done
echo "enum toString, fixed-array equality and default() of a String from TIR: ok"

# A case pattern under another case pattern (`Err(Malformed(at, why))`): the inner union is opened on the payload
# on TIR, the same output as the AST path, and nothing kept on the AST path.
npsrc=scripts/ci/native-via-tir/nestedpat.l
"$lyric_bin" build --target native --no-via-tir "$npsrc" -o "$work/np_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$npsrc" -o "$work/np_tir" 2> "$work/np_census.txt" >/dev/null
cat "$work/np_census.txt"
"$work/np_ast" > "$work/np_ast.out"
"$work/np_tir" > "$work/np_tir.out"
diff -u "$work/np_ast.out" "$work/np_tir.out"
printf 'ok 5\nunsupported native\nmalformed 3 bad\n12\n' | diff -u - "$work/np_tir.out"
grep -q '^  fallback:' "$work/np_census.txt" && {
  echo "::error::nestedpat.l: a function stayed on the AST path"
  exit 1
}
echo "nested case patterns: ok"

# An array element passed by reference beside the array it lives in (D179): copied in and out around the call
# on TIR, the same output as the AST path, and nothing kept on the AST path.
esrc=scripts/ci/native-via-tir/elemcopy.l
"$lyric_bin" build --target native --no-via-tir "$esrc" -o "$work/e_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$esrc" -o "$work/e_tir" 2> "$work/e_census.txt" >/dev/null
cat "$work/e_census.txt"
"$work/e_ast" > "$work/e_ast.out"
"$work/e_tir" > "$work/e_tir.out"
diff -u "$work/e_ast.out" "$work/e_tir.out"
printf '102\n2\n7\n' | diff -u - "$work/e_tir.out"
grep -q '^  fallback:' "$work/e_census.txt" && {
  echo "::error::elemcopy.l: a function stayed on the AST path"
  exit 1
}
echo "array element copy-in/copy-out: ok"

# Module-level `val`s (docs/70 phase 4a part 6, D535): literals inlined, strings built at the read, computed
# values behind `mvensure`, every function from TIR, the same output, then under AddressSanitizer.
gsrc=scripts/ci/native-via-tir/globals.l
"$lyric_bin" build --target native --no-via-tir "$gsrc" -o "$work/g_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$gsrc" -o "$work/g_tir" 2> "$work/g_census.txt" >/dev/null
cat "$work/g_census.txt"
"$work/g_ast" > "$work/g_ast.out"
"$work/g_tir" > "$work/g_tir.out"
diff -u "$work/g_ast.out" "$work/g_tir.out"
printf '42\n6000000000\n82\ngv\nhello gv\nhello gv\n-5x1.5true\n' | diff -u - "$work/g_tir.out"
grep -q '^native via-TIR: 9 of 9 functions lowered from TIR' "$work/g_census.txt" || {
  echo "::error::expected every function of globals.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/g_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/g_asan"
"$work/g_asan" > "$work/g_asan.out"
diff -u "$work/g_tir.out" "$work/g_asan.out"
echo "globals under AddressSanitizer: clean"

# Generic interfaces (#7791, D863): `Holder[Int]`, `Holder[String]` and `Pair[Int, String]` laid out per
# instantiation, impls of them for records, interface-typed parameters and bindings, a default method
# called on the concrete record and through the interface, every function from TIR, the same output,
# then under AddressSanitizer (the interface boxes are reference counted).
gisrc=scripts/ci/native-via-tir/genericifaces.l
"$lyric_bin" build --target native --no-via-tir "$gisrc" -o "$work/gi_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$gisrc" -o "$work/gi_tir" 2> "$work/gi_census.txt" >/dev/null
cat "$work/gi_census.txt"
"$work/gi_ast" > "$work/gi_ast.out"
"$work/gi_tir" > "$work/gi_tir.out"
diff -u "$work/gi_ast.out" "$work/gi_tir.out"
printf '19\nab!\n7x\n4\n9\nw\nabab\n' | diff -u - "$work/gi_tir.out"
grep -q '^native via-TIR: 12 of 12 functions lowered from TIR' "$work/gi_census.txt" || {
  echo "::error::expected every function of genericifaces.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/gi_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/gi_asan"
"$work/gi_asan" > "$work/gi_asan.out"
diff -u "$work/gi_tir.out" "$work/gi_asan.out"
echo "generic interfaces under AddressSanitizer: clean"

# An impl of a generic interface for a generic record (`impl[T] Holder[T] for Box[T]`) is laid out per
# instance of the record: calls through `Holder[Int]` and `Holder[String]` over `Box[Int]` and `Box[String]`,
# the same output from both paths, then under AddressSanitizer.
gisrc2=scripts/ci/native-via-tir/genericifaces_generic_impl.l
"$lyric_bin" build --target native --no-via-tir "$gisrc2" -o "$work/gg_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$gisrc2" -o "$work/gg_tir" 2> "$work/gg_census.txt" >/dev/null
cat "$work/gg_census.txt"
"$work/gg_ast" > "$work/gg_ast.out"
"$work/gg_tir" > "$work/gg_tir.out"
diff -u "$work/gg_ast.out" "$work/gg_tir.out"
printf '4\n9\n14\nab!\n4\n' | diff -u - "$work/gg_tir.out"
clang -O1 -g -fsanitize=address -Wno-override-module "$work/gg_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/gg_asan"
"$work/gg_asan" > "$work/gg_asan.out"
diff -u "$work/gg_tir.out" "$work/gg_asan.out"
echo "generic interface impl for a generic record under AddressSanitizer: clean"

# An impl of a generic interface over a generic union (`impl[T] Holder[T] for Wrap[T]`, D891): the union is a heap object, its
# vtable is laid out per instance as a generic record's is.  Called through the interface at two instantiations, on the
# union value and as an inherited default; the same output from both paths, then under AddressSanitizer.
guisrc=scripts/ci/native-via-tir/genericifaces_union_impl.l
"$lyric_bin" build --target native --no-via-tir "$guisrc" -o "$work/gu_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$guisrc" -o "$work/gu_tir" 2> "$work/gu_census.txt" >/dev/null
cat "$work/gu_census.txt"
"$work/gu_ast" > "$work/gu_ast.out"
"$work/gu_tir" > "$work/gu_tir.out"
diff -u "$work/gu_ast.out" "$work/gu_tir.out"
printf '4\n9\n14\nab!\n4\n' | diff -u - "$work/gu_tir.out"
clang -O1 -g -fsanitize=address -Wno-override-module "$work/gu_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/gu_asan"
"$work/gu_asan" > "$work/gu_asan.out"
diff -u "$work/gu_tir.out" "$work/gu_asan.out"
echo "generic interface impl for a generic union under AddressSanitizer: clean"

# Type arguments spelled through an alias (`Box[Meters]`, `List[Label]`, `Option[Meters]`) name the same instances as the
# underlying type (docs/70 phase 4a, #9370 item 5): every function from TIR, the same output from both paths.
aisrc=scripts/ci/native-via-tir/aliasinst.l
"$lyric_bin" build --target native --no-via-tir "$aisrc" -o "$work/ai_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$aisrc" -o "$work/ai_tir" 2> "$work/ai_census.txt" >/dev/null
cat "$work/ai_census.txt"
"$work/ai_ast" > "$work/ai_ast.out"
"$work/ai_tir" > "$work/ai_tir.out"
diff -u "$work/ai_ast.out" "$work/ai_tir.out"
printf '6\nab!\n7\n9\n' | diff -u - "$work/ai_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/ai_census.txt" || {
  echo "::error::expected every function of aliasinst.l to be lowered from TIR"
  exit 1
}
echo "alias type arguments: ok"

# Module-level values (docs/70 phase 4a, step 2 of the AST-path deletion): literal initialisers inlined at each use at the
# declared width (Int, Long, Byte, Double, Char, Bool, String, negated), and the initialisers that run on first read in
# dependency order (a value reading another, one calling a function, one building a String).  Every function from TIR,
# the same output from both paths.
mvsrc=scripts/ci/native-via-tir/modulevals.l
"$lyric_bin" build --target native --no-via-tir "$mvsrc" -o "$work/mv_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$mvsrc" -o "$work/mv_tir" 2> "$work/mv_census.txt" >/dev/null
cat "$work/mv_census.txt"
"$work/mv_ast" > "$work/mv_ast.out"
"$work/mv_tir" > "$work/mv_tir.out"
diff -u "$work/mv_ast.out" "$work/mv_tir.out"
printf '5 7 -3 -9\n200 2.5 -0.5 q\ntrue lit\n11 21 xy\n12\n' | diff -u - "$work/mv_tir.out"
grep -q '^native via-TIR: 5 of 5 functions lowered from TIR' "$work/mv_census.txt" || {
  echo "::error::expected every function of modulevals.l to be lowered from TIR"
  exit 1
}
LYRIC_NATIVE_TIR_TRACE=1 "$lyric_bin" build --target native --via-tir "$mvsrc" -o "$work/mv_trace" > "$work/mv_trace.txt" 2>&1
if grep -q 'takes the AST literal' "$work/mv_trace.txt"; then
  echo "::error::a module-level literal of modulevals.l still takes the AST literal"
  grep 'takes the AST literal' "$work/mv_trace.txt"
  exit 1
fi
echo "module-level values: ok"

# `==` on a by-value record with a Float field through a type parameter (D1047): the monomorphiser leaves an `IoEq` on the
# instance, and the native lowering compares field by field under D172 (equal when `==` holds or both are NaN; 0.0 and -0.0
# are equal; a String field by content).  Every function from TIR, the same output from both paths.
vesrc=scripts/ci/native-via-tir/valueeq.l
"$lyric_bin" build --target native --no-via-tir "$vesrc" -o "$work/ve_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$vesrc" -o "$work/ve_tir" 2> "$work/ve_census.txt" >/dev/null
cat "$work/ve_census.txt"
"$work/ve_ast" > "$work/ve_ast.out"
"$work/ve_tir" > "$work/ve_tir.out"
diff -u "$work/ve_ast.out" "$work/ve_tir.out"
printf 'yn\nyy\nyn\nyn\n' | diff -u - "$work/ve_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/ve_census.txt" || {
  echo "::error::expected every function of valueeq.l to be lowered from TIR"
  exit 1
}
echo "by-value record equality: ok"

# Map keys that are unions, records and arrays, and `==` on maps (D1044): an equal key built elsewhere finds the entry.
sksrc=scripts/ci/native-via-tir/structkeys.l
"$lyric_bin" build --target native --no-via-tir "$sksrc" -o "$work/sk_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$sksrc" -o "$work/sk_tir" 2> "$work/sk_census.txt" >/dev/null
cat "$work/sk_census.txt"
"$work/sk_ast" > "$work/sk_ast.out"
"$work/sk_tir" > "$work/sk_tir.out"
diff -u "$work/sk_ast.out" "$work/sk_tir.out"
printf '3 11 yn\n2 6 7\n1 9\ny2n\nyn\n' | diff -u - "$work/sk_tir.out"
grep -q '^native via-TIR: 2 of 2 functions lowered from TIR' "$work/sk_census.txt" || {
  echo "::error::expected every function of structkeys.l to be lowered from TIR"
  exit 1
}
echo "structured map keys: ok"

# A by-value record (all-scalar fields) used as an interface it implements (#9477): copied into a `__box<R>` the
# interface value owns, whose vtable slots are thunks.  Plain and generic interfaces, called through the interface and
# on the record, an inherited default; every function lowered from TIR, the same output from both paths, then
# under AddressSanitizer.
bvsrc=scripts/ci/native-via-tir/byvalueiface.l
"$lyric_bin" build --target native --no-via-tir "$bvsrc" -o "$work/bv_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$bvsrc" -o "$work/bv_tir" 2> "$work/bv_census.txt" >/dev/null
cat "$work/bv_census.txt"
"$work/bv_ast" > "$work/bv_ast.out"
"$work/bv_tir" > "$work/bv_tir.out"
diff -u "$work/bv_ast.out" "$work/bv_tir.out"
printf '7\n8\n10\n10\n' | diff -u - "$work/bv_tir.out"
grep -q '^native via-TIR: 6 of 6 functions lowered from TIR' "$work/bv_census.txt" || {
  echo "::error::expected every function of byvalueiface.l to be lowered from TIR"
  exit 1
}
clang -O1 -g -fsanitize=address -Wno-override-module "$work/bv_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/bv_asan"
"$work/bv_asan" > "$work/bv_asan.out"
diff -u "$work/bv_tir.out" "$work/bv_asan.out"
echo "by-value record used as an interface under AddressSanitizer: clean"

# An impl whose target is a union (#9470, D868): a union that implements an interface is a heap object, its vtable is
# laid out like a record's.  Called through the interface, on the union value and as an inherited default; the same
# output from both paths, then under AddressSanitizer.
uisrc=scripts/ci/native-via-tir/unionimpl.l
"$lyric_bin" build --target native --no-via-tir "$uisrc" -o "$work/ui_ast" >/dev/null
LYRIC_KEEP_LL=1 "$lyric_bin" build --target native --via-tir "$uisrc" -o "$work/ui_tir" 2> "$work/ui_census.txt" >/dev/null
cat "$work/ui_census.txt"
"$work/ui_ast" > "$work/ui_ast.out"
"$work/ui_tir" > "$work/ui_tir.out"
diff -u "$work/ui_ast.out" "$work/ui_tir.out"
printf '3\n16\n5\n18\n' | diff -u - "$work/ui_tir.out"
clang -O1 -g -fsanitize=address -Wno-override-module "$work/ui_tir.ll" lyric-rt/build-asan-tir/lyric_rt.a -lm -lpthread -ldl -o "$work/ui_asan"
"$work/ui_asan" > "$work/ui_asan.out"
diff -u "$work/ui_tir.out" "$work/ui_asan.out"
echo "impl for a union under AddressSanitizer: clean"

# `config { }` fields (docs/70 phase 4a): each field's reader function is added before the check, so the TIR builder
# builds its body and no initialiser stays on the AST path.
cfgsrc=scripts/ci/native-via-tir/config.l
"$lyric_bin" build --target native --no-via-tir "$cfgsrc" -o "$work/c_ast" >/dev/null
"$lyric_bin" build --target native --via-tir "$cfgsrc" -o "$work/c_tir" 2> "$work/c_census.txt" >/dev/null
cat "$work/c_census.txt"
"$work/c_ast" > "$work/c_ast.out"
"$work/c_tir" > "$work/c_tir.out"
diff -u "$work/c_ast.out" "$work/c_tir.out"
printf '8080\n5000000000\n0.5\n2.25\ntrue\nsvc\n-3\n' | diff -u - "$work/c_tir.out"
if grep -q '^  fallback:' "$work/c_census.txt"; then
  echo "::error::config.l has a TIR fallback"
  exit 1
fi

# A `match` on a bare case name two packages' enums share (docs/70 phase 4a): the scrutinee has no type of its own, the
# checker settles it against the arms and proves the match exhaustive, so nothing falls back for want of a proof.
scf=scripts/ci/native-via-tir/sharedcase/lyric.toml
"$lyric_bin" build --manifest "$scf" --target native --no-via-tir -o "$work/sc_ast" >/dev/null
"$lyric_bin" build --manifest "$scf" --target native --via-tir -o "$work/sc_tir" 2> "$work/sc_census.txt" >/dev/null
cat "$work/sc_census.txt"
"$work/sc_ast" > "$work/sc_ast.out"
"$work/sc_tir" > "$work/sc_tir.out"
diff -u "$work/sc_ast.out" "$work/sc_tir.out"
printf '11\n10\n' | diff -u - "$work/sc_tir.out"
if grep -q '^  fallback:' "$work/sc_census.txt"; then
  echo "::error::the shared-case project has a TIR fallback"
  exit 1
fi

# Two packages written alike (docs/70 phase 3c, D1036): a package built after another sees its items, and a function of
# the same name at the same position in its file must not take the other package's symbol, which swapped the two
# `run` functions between their units and left both on the AST path.
snf=scripts/ci/native-via-tir/samenames/lyric.toml
"$lyric_bin" build --manifest "$snf" --target native --no-via-tir -o "$work/sn_ast" >/dev/null
"$lyric_bin" build --manifest "$snf" --target native --via-tir -o "$work/sn_tir" 2> "$work/sn_census.txt" >/dev/null
cat "$work/sn_census.txt"
"$work/sn_ast" > "$work/sn_ast.out"
"$work/sn_tir" > "$work/sn_tir.out"
diff -u "$work/sn_ast.out" "$work/sn_tir.out"
printf '11\n12\n' | diff -u - "$work/sn_tir.out"
if grep -q '^  fallback:' "$work/sn_census.txt"; then
  echo "::error::the same-names project has a TIR fallback"
  exit 1
fi

# Integer overflow (D163): the checks the elaborator would have rewritten into the AST.
LYRIC_BIN="$lyric_bin" bash scripts/ci/native-via-tir-overflow-e2e.sh

echo "native-via-tir-e2e: ok"

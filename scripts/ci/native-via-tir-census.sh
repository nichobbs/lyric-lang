#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-via-tir-census.sh - the native self-tests that build through the real
# pipeline, run with the TIR lowering on (docs/70 §12.2, phase 4a, D520).
#
# `LYRIC_NATIVE_VIA_TIR=1` makes every native build in these suites lower the
# functions TIR covers from TIR (own packages and the bundled standard library)
# and keep the rest on the AST path, so a function TIR lowers differently from
# the AST path fails the suite that exercises it.  Suites that call
# `codegenNativePackage` on a parsed file skip the middle end and cannot reach
# TIR; they move to the bridge pipeline when the AST entry is deleted.
#
# Known gaps are listed below with their tracking issue; a suite is removed from
# the list only when its issue is fixed, never to make a run green.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/native-via-tir-census.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"

export LYRIC_NATIVE_VIA_TIR=1
census_out="$(mktemp "${TMPDIR:-/tmp}/via-tir-census.XXXXXX")"
trap 'rm -f "$census_out"' EXIT

# Test modules that import compiler packages.
for t in \
  lyric-compiler/lyric/llvm_invariant_boundary_self_test.l \
  lyric-compiler/lyric/llvm_collections_self_test.l \
  lyric-compiler/lyric/llvm_stdlib_self_test.l ; do
  echo "=== $t (via TIR) ==="
  LYRIC_LOAD_COMPILER=1 "$lyric_bin" test "$t" 2>&1 | tee "$census_out"
  # `formatN` in a bundled package that does not import `Std.String` is a call of `Std.String.formatArgs` in TIR
  # (D885, D900), not the built-in the native lowering has no case for.
  if grep -q 'fallback: builtin format' "$census_out"; then
    echo "::error::$t has a formatN built-in left in TIR"
    exit 1
  fi
done

# Cross-target suites, built for native.
# Not listed: named_arg_eval_order_self_test.l - the TIR call build reads a plain local after a later
# argument's inout call changed it (nichobbs/lyric-lang#9076).
# Not listed: inout_array_element_self_test.l - the TIR call build evaluates the computed index of an inout
# array element after later named arguments (D171, nichobbs/lyric-lang#9383); it was hidden while a module-level
# value forced the functions reading it onto the AST path.
for t in \
  lyric-compiler/lyric/slice_fastpath_self_test.l \
  lyric-compiler/lyric/labelled_loops_self_test.l \
  lyric-compiler/lyric/distinct_ops_self_test.l \
  lyric-compiler/lyric/record_semantics_self_test.l \
  lyric-compiler/lyric/float32_self_test.l \
  lyric-compiler/lyric/record_arith_self_test.l \
  lyric-compiler/lyric/overflow_self_test.l \
  lyric-compiler/lyric/record_eq_self_test.l \
  lyric-compiler/lyric/byvalue_record_self_test.l \
  lyric-compiler/lyric/unit_value_self_test.l \
  lyric-compiler/lyric/inline_union_self_test.l \
  lyric-compiler/lyric/generic_ctor_open_arg_self_test.l \
  lyric-compiler/lyric/generic_ctor_widening_self_test.l \
  lyric-compiler/lyric/inout_receiver_self_test.l \
  lyric-stdlib/tests/annotation_meta_native_tests.l \
  lyric-stdlib/tests/linalg_tests.l ; do
  echo "=== $t (--target native, via TIR) ==="
  "$lyric_bin" test --target native "$t" 2>&1 | tee "$census_out"
  # Strict (D909): a function left on the AST path is an error.  `String.normalize` is a documented native refusal
  # (docs/01), the one reason never counted; `Box::into[Int]` of inout_receiver_self_test.l is the one known
  # fallback, a generic instance named by the AST path's own spelling, and goes with the AST path (docs/70 §13).
  extra='cat'
  if [ "$t" = "lyric-compiler/lyric/inout_receiver_self_test.l" ]; then
    extra='grep -v Box::into\[Int\]'
  fi
  if grep -E '^  fallback: ' "$census_out" | grep -v 'builtin String.normalize' | $extra | grep -q .; then
    echo "::error::$t has functions on the AST path"
    exit 1
  fi
done
echo "native-via-tir-census: ok"

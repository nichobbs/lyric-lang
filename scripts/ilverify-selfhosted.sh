#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# ilverify-selfhosted.sh — verify the IL emitted by the SELF-HOSTED MSIL
# emitter is valid (no StackUnexpected / invalid-IL).
#
# The legacy F# mint build (now fully decommissioned) emitted valid IL
# trivially and told us nothing about the self-hosted emitter.  This gate
# instead emits the whole `Lyric.Cli` compiler closure with the SELF-HOSTED
# emitter (the AOT binary routes `--target dotnet` through `Msil.Bridge`) and
# runs `ilverify` over every emitted DLL.  This is the guard the emitter has
# lacked: self-hosted-emitter IL bugs (e.g. union match-arm type tracking)
# were invisible to the F# build and only surfaced in the download-seed AOT
# release path as `ilc CodeGenerationFailedException` / runtime
# `InvalidProgramException`.  See #3943.
#
# A second phase (#7755) compiles a set of consumer-side self-tests
# (generators, legacy erased collections, ...) with `lyric test --target
# dotnet` and verifies each emitted test DLL; see step 4 below.
#
# Usage:
#   scripts/ilverify-selfhosted.sh [lyric-bin]
#
# Requires: a stage-1 bundle (.bootstrap/stage1) and the AOT entry-point built
# against it (or pass an explicit self-hosted `lyric` binary as $1).  Installs
# `dotnet-ilverify` as a global tool if absent.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_ROOT/.bootstrap"
BUILD_CONFIG="${BUILD_CONFIG:-Release}"
if [[ -z "${DOTNET_ROOT:-}" || ! -d "$DOTNET_ROOT" ]]; then
  if [[ -d "/usr/share/dotnet" ]]; then
    DOTNET_ROOT="/usr/share/dotnet"
  elif [[ -d "/opt/homebrew/opt/dotnet/libexec" ]]; then
    DOTNET_ROOT="/opt/homebrew/opt/dotnet/libexec"
  elif [[ -d "/usr/local/share/dotnet" ]]; then
    DOTNET_ROOT="/usr/local/share/dotnet"
  elif [[ -d "/usr/lib/dotnet" ]]; then
    DOTNET_ROOT="/usr/lib/dotnet"
  elif [[ -d "$HOME/.dotnet" ]]; then
    DOTNET_ROOT="$HOME/.dotnet"
  else
    DOTNET_ROOT="/usr/share/dotnet"
  fi
fi

LYRIC_BIN="${1:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/$BUILD_CONFIG/lyric}"
if [[ ! -x "$LYRIC_BIN" ]]; then
  echo "FATAL: self-hosted lyric binary not found at $LYRIC_BIN" >&2
  echo "  build it first: ./scripts/bootstrap.sh --stage 1 && (cd bootstrap && dotnet build src/Lyric.Cli.Aot -c $BUILD_CONFIG)" >&2
  exit 2
fi

# Ensure ilverify is available.
ILVERIFY="$(command -v ilverify || true)"
if [[ -z "$ILVERIFY" ]]; then
  export PATH="$PATH:$HOME/.dotnet/tools"
  ILVERIFY="$(command -v ilverify || true)"
fi
if [[ -z "$ILVERIFY" ]]; then
  echo "[ilverify] installing dotnet-ilverify global tool"
  # ilverify of the pinned SDK's major: a newer one ships no tool settings
  # for an older SDK (#8987).
  ilverify_major="$(sed -n 's/.*"version"[^0-9]*\([0-9][0-9]*\)\..*/\1/p' "$REPO_ROOT/bootstrap/global.json" | head -1)"
  dotnet tool install -g dotnet-ilverify --version "${ilverify_major}.0.0" >/dev/null 2>&1 || true
  export PATH="$PATH:$HOME/.dotnet/tools"
  ILVERIFY="$(command -v ilverify || true)"
fi
[[ -n "$ILVERIFY" ]] || { echo "FATAL: ilverify not available" >&2; exit 2; }

# 1. Emit the self-hosted compiler closure (per-package DLLs) with the
#    self-hosted emitter — TWICE, so the closure is ARITY-CONSISTENT.
#
# Why two passes:  the self-hosted emitter stamps the CLR arity suffix on
# generic TypeDefs (`Std.Core.Option`1`), but its cross-assembly *TypeRef*
# path matches whatever `Lyric.Stdlib.Core.dll` it detects on disk
# (`Mdr.detectStdlibCoreDllUsesAritySuffix`): the F# bootstrap stdlib omits
# the suffix (`Std.Core.Option`), the self-hosted stdlib carries it.  In a
# MINT build the on-disk Core beside the binary is the F#-emitted one, so a
# single-pass emit produces consumers that reference `Std.Core.Option` (no
# suffix) while the freshly-emitted stdlib defines `Std.Core.Option`1` — an
# *internal* mismatch that makes ilverify report ~1300 spurious
# `[ClassLoadGeneral] Failed to load type 'Std.Core.Option'` errors that say
# nothing about the emitter's IL validity (#3943).
#
# To "check what's actually going on" we must verify a set where the emitter,
# the compiler/CLI, and the stdlib are all self-hosted *and consistent*.  So:
#   pass 1 → $OUT      : produces a self-hosted (arity-suffixed) stdlib.
#   pass 2 → $OUT2     : re-emit with LYRIC_STDLIB_BIN=$OUT so the consumer
#                        TypeRefs detect the arity stdlib and match it.
# We verify $OUT2 against $OUT2's own DLLs: arity refs ↔ arity defs.
OUT="$BUILD_DIR/ilverify-out"
OUT2="$BUILD_DIR/ilverify-out2"
rm -rf "$OUT" "$OUT2"; mkdir -p "$OUT" "$OUT2"
DRIVER_DIR="$BUILD_DIR/ilverify-driver"
rm -rf "$DRIVER_DIR"; mkdir -p "$DRIVER_DIR"
cat > "$DRIVER_DIR/driver.l" <<'EOF'
// Auto-generated driver: pull the whole Lyric.Cli compiler closure + its
// stdlib import closure so the self-hosted emitter emits every package DLL.
package Lyric.IlverifyDriver
import Lyric.Cli
import Std.Time
import Std.Math
import Std.Testing.Mocking
func main(): Unit { }
EOF

echo "[ilverify] pass 1: emitting self-hosted closure via $LYRIC_BIN"
"$LYRIC_BIN" --internal-perpackage-build "$DRIVER_DIR/driver.l" "$OUT" --target dotnet \
  || { echo "FATAL: self-hosted closure emit (pass 1) failed" >&2; exit 1; }
[[ -f "$OUT/Lyric.Stdlib.Core.dll" ]] \
  || { echo "FATAL: pass 1 did not emit Lyric.Stdlib.Core.dll into $OUT" >&2; exit 1; }

echo "[ilverify] pass 2: re-emitting against the self-hosted (arity) stdlib in $OUT"
LYRIC_STDLIB_BIN="$OUT" "$LYRIC_BIN" --internal-perpackage-build "$DRIVER_DIR/driver.l" "$OUT2" --target dotnet \
  || { echo "FATAL: self-hosted closure emit (pass 2) failed" >&2; exit 1; }

emitted="$(ls "$OUT2"/Lyric.*.dll 2>/dev/null | wc -l)"
[[ "$emitted" -gt 0 ]] || { echo "FATAL: no Lyric.*.dll emitted into $OUT2" >&2; exit 1; }
echo "[ilverify] emitted $emitted Lyric DLL(s) (arity-consistent closure)"

# 2. Build the reference set: every emitted DLL + the shared framework +
#    the self-hosted Lyric.Stdlib.dll bundle.
#
# WHY Lyric.Stdlib.dll is required:
#   `stdlibAssemblyName()` (codegen.l) maps every `Std.*` type (except the
#   Http/async surface) to AssemblyRef `"Lyric.Stdlib"` — the single bundle
#   identity mandated by D111.  `--internal-perpackage-build` only emits
#   per-package DLLs (`Lyric.Stdlib.Core.dll`, …), not the bundle, so without
#   this line every compiler-package method whose signature references a stdlib
#   type produces `[FileLoadErrorGeneric] Failed to load assembly 'Lyric.Stdlib'`
#   — masking all real IL-validity signal with ~1500 spurious errors.
#
# `stage-selfhosted-stdlib.sh` (run by the build job) already built a
# self-hosted, arity-consistent `Lyric.Stdlib.dll` and deployed it beside the
# AOT binary, so we just need to include it here.  The per-package HTTP/async
# DLLs beside it cover the `Lyric.Stdlib.Http` etc. references.
SYSDIR="$(dirname "$(ls "$DOTNET_ROOT"/shared/Microsoft.NETCore.App/*/System.Runtime.dll 2>/dev/null | sort | tail -1)")"
[[ -d "$SYSDIR" ]] || { echo "FATAL: could not locate Microsoft.NETCore.App shared framework under $DOTNET_ROOT" >&2; exit 2; }

LYRIC_DIR="$(dirname "$LYRIC_BIN")"

refs=()
for d in "$OUT2"/*.dll; do refs+=( -r "$d" ); done
# Include the self-hosted Lyric.Stdlib.dll bundle (and per-package HTTP DLLs)
# from the AOT binary's lib dir so `Lyric.Stdlib` assembly references resolve.
if [[ -f "$LYRIC_DIR/Lyric.Stdlib.dll" ]]; then
  refs+=( -r "$LYRIC_DIR/Lyric.Stdlib.dll" )
else
  echo "[ilverify] WARNING: Lyric.Stdlib.dll not found beside the AOT binary — FileLoadErrorGeneric errors expected" >&2
  echo "[ilverify]   Run scripts/stage-selfhosted-stdlib.sh first to produce it" >&2
fi
for d in "$LYRIC_DIR"/Lyric.Stdlib.*.dll; do
  [[ -f "$d" ]] && refs+=( -r "$d" )
done
for d in "$SYSDIR"/*.dll; do refs+=( -r "$d" ); done

# 3. Verify each emitted Lyric package DLL.  Bucket findings:
#    * IL-validity   — StackUnexpected / StackUnderflow / PathStackDepth / …:
#                      genuine self-hosted MSIL emitter bugs.  GATE-BLOCKING.
#    * resolution    — ClassLoadGeneral / MissingMethod / FileLoadErrorGeneric:
#                      ilverify could not load a referenced type, method, or
#                      assembly.  Dominated by extern-FFI host shims whose BCL
#                      targets ilverify cannot resolve reflection-only
#                      (`System.Text.Json.JsonElement` nested enumerators,
#                      `Dictionary`.KeyCollection, `Task`1`, …).
#                      INFORMATIONAL — not an IL-validity defect.
il_errors=0
res_errors=0
il_failed_dlls=()
res_failed_dlls=()
for d in "$OUT2"/Lyric.*.dll; do
  name="$(basename "$d")"
  out="$("$ILVERIFY" "$d" "${refs[@]}" 2>&1 || true)"
  errlines="$(printf '%s\n' "$out" | grep '\[IL\]: Error' || true)"
  [[ -z "$errlines" ]] && continue
  il="$(printf '%s\n' "$errlines" | grep -vE 'ClassLoadGeneral|MissingMethod|FileLoadErrorGeneric' | grep -c '\[IL\]: Error' || true)"
  res="$(printf '%s\n' "$errlines" | grep -cE 'ClassLoadGeneral|MissingMethod|FileLoadErrorGeneric' || true)"
  if [[ "$il" -gt 0 ]]; then
    echo "::group::$name — $il IL-validity error(s)"
    printf '%s\n' "$errlines" | grep -vE 'ClassLoadGeneral|MissingMethod|FileLoadErrorGeneric' | sed 's/^/  /'
    echo "::endgroup::"
    il_errors=$((il_errors + il)); il_failed_dlls+=( "$name:$il" )
  fi
  if [[ "$res" -gt 0 ]]; then
    res_errors=$((res_errors + res)); res_failed_dlls+=( "$name:$res" )
  fi
done

echo ""
echo "[ilverify] ==== summary (arity-consistent self-hosted closure) ===="
echo "[ilverify] DLLs verified                : $emitted"
echo "[ilverify] IL-validity errors (gate)    : $il_errors across ${#il_failed_dlls[@]} DLL(s)"
echo "[ilverify] resolution/extern (info only): $res_errors across ${#res_failed_dlls[@]} DLL(s)"
if [[ "$res_errors" -gt 0 ]]; then
  echo "[ilverify]   (ClassLoadGeneral/MissingMethod/FileLoadErrorGeneric — ilverify"
  echo "[ilverify]    cannot reflection-load extern-FFI BCL targets or optional"
  echo "[ilverify]    assembly refs; not IL-validity defects)"
  for fd in "${res_failed_dlls[@]}"; do echo "[ilverify]   - $fd"; done
fi

closure_ok=1
if [[ "$il_errors" -eq 0 ]]; then
  echo "[ilverify] OK: self-hosted-emitted IL is verifiable ($emitted DLLs, 0 IL-validity errors)"
else
  closure_ok=0
  echo "[ilverify] FAIL: $il_errors IL-validity error(s) across ${#il_failed_dlls[@]} DLL(s):" >&2
  for fd in "${il_failed_dlls[@]}"; do echo "  - $fd" >&2; done
  echo "[ilverify] These are self-hosted MSIL emitter bugs (see #3943)." >&2
fi

# 4. Verify the compiled output of consumer-side self-tests (#7755).
#
# The closure above is compiler/stdlib code; it never exercises user-program
# shapes such as a `for` over a generator, a legacy erased `List`/`Set`/`Map`
# receiver, or a `Self`-returning interface call — the consumer code where
# `object`-erased values met typed call slots without a `castclass`.  Compile
# each self-test below with `lyric test --target dotnet` (which runs it, so a
# runtime failure fails the gate too) and verify the test DLL it emits into
# `<dir>/.lyric-test/<stem>.dll`, referencing the stdlib DLLs staged beside it.
# Every ilverify error is gate-blocking here, resolution errors included: the
# test DLLs reference only the stdlib and the shared framework, all present.
SELF_TESTS=(
  lyric-compiler/lyric/generator_for_loop_self_test.l
  lyric-compiler/lyric/async_generator_self_test.l
  lyric-compiler/lyric/generator_control_flow_self_test.l
  lyric-compiler/lyric/generator_control_flow_dotnet_self_test.l
  lyric-compiler/lyric/generator_dispose_self_test.l
  lyric-compiler/lyric/for_loop_dispose_enumerable_self_test.l
  lyric-compiler/lyric/for_loop_dispose_extern_self_test.l
  lyric-compiler/lyric/extern_iter_self_test.l
  lyric-compiler/lyric/async_for_loop_suspend_self_test.l
  lyric-compiler/lyric/async_match_suspend_self_test.l
  lyric-compiler/lyric/async_sm_self_test.l
  lyric-compiler/lyric/aspect_weave_self_test.l
  lyric-compiler/lyric/method_default_args_self_test.l
  lyric-compiler/lyric/default_overload_self_test.l
  lyric-compiler/lyric/covariant_conversion_self_test.l
  lyric-compiler/lyric/generator_closure_var_capture_self_test.l
  lyric-compiler/lyric/closure_captured_var_byref_self_test.l
  lyric-compiler/lyric/closure_shadow_self_test.l
  lyric-compiler/lyric/generic_closure_self_test.l
  lyric-compiler/lyric/inout_receiver_self_test.l
  lyric-compiler/lyric/inout_receiver_closure_self_test.l
  lyric-compiler/lyric/inout_array_element_self_test.l
  lyric-compiler/lyric/propagate_ctor_operand_self_test.l
  lyric-compiler/lyric/propagate_ctor_operand_try_self_test.l
  lyric-compiler/lyric/inout_array_element_try_self_test.l
  lyric-compiler/lyric/dot_named_byref_self_test.l
  lyric-compiler/lyric/dot_named_receivers_self_test.l
  lyric-compiler/lyric/protected_byref_self_test.l
  lyric-compiler/lyric/inout_aliasing_self_test.l
  lyric-compiler/lyric/inout_aliasing_closure_self_test.l
  lyric-compiler/lyric/inout_loop_cache_self_test.l
  lyric-compiler/lyric/hoisted_literal_shape_self_test.l
  lyric-compiler/lyric/unit_value_self_test.l
  lyric-compiler/lyric/member_local_shadow_self_test.l
  lyric-compiler/lyric/member_local_shadow_panics_self_test.l
  lyric-compiler/lyric/literal_arg_shape_self_test.l
  lyric-compiler/lyric/erased_receiver_narrowing_self_test.l
  lyric-compiler/lyric/erased_receiver_narrowing_dotnet_self_test.l
  lyric-compiler/lyric/impl_generic_target_self_test.l
  lyric-compiler/lyric/erased_slot_widen_self_test.l
  lyric-compiler/lyric/list_insert_self_test.l
  lyric-compiler/lyric/list_literal_join_self_test.l
  lyric-compiler/lyric/tuple_expected_type_self_test.l
  lyric-compiler/lyric/expected_type_inference_self_test.l
  lyric-compiler/lyric/await_hoist_typed_self_test.l
  lyric-compiler/lyric/expected_type_propagation_self_test.l
  lyric-compiler/lyric/generic_ctor_open_arg_self_test.l
  lyric-compiler/lyric/generic_ctor_widening_self_test.l
  lyric-compiler/lyric/named_arg_eval_order_self_test.l
  lyric-compiler/lyric/branch_binding_ctor_type_self_test.l
  lyric-compiler/lyric/generic_ctor_unsigned_widening_self_test.l
  lyric-compiler/lyric/unannotated_list_result_self_test.l
  lyric-compiler/lyric/long_store_widen_self_test.l
  lyric-compiler/lyric/mixed_width_arith_self_test.l
  lyric-compiler/lyric/mixed_width_unsigned_self_test.l
  lyric-compiler/lyric/unsigned_widen_self_test.l
  lyric-compiler/lyric/unsigned_typed_ops_self_test.l
  lyric-compiler/lyric/unsigned_literal_max_self_test.l
  lyric-compiler/lyric/signed_literal_suffix_range_self_test.l
  lyric-compiler/lyric/generic_record_var_field_self_test.l
  lyric-compiler/lyric/range_subtype_self_test.l
  lyric-compiler/lyric/slice_array_abi_self_test.l
  lyric-compiler/lyric/slice_literal_binding_array_self_test.l
  lyric-compiler/lyric/slice_fastpath_self_test.l
  lyric-compiler/lyric/list_literal_index_self_test.l
  lyric-compiler/lyric/generic_extern_methodspec_self_test.l
  lyric-compiler/lyric/generic_extern_param_self_test.l
  lyric-compiler/lyric/unit_func_ref_action_self_test.l
  lyric-compiler/lyric/contract_generic_call_self_test.l
  lyric-compiler/lyric/conversion_name_resolution_self_test.l
  lyric-compiler/lyric/bare_func_ref_self_test.l
  lyric-compiler/lyric/inout_self_param_self_test.l
  lyric-compiler/lyric/union_named_arg_order_self_test.l
  lyric-compiler/lyric/impl_self_spelling_self_test.l
  lyric-compiler/lyric/local_as_pattern_self_test.l
  lyric-compiler/lyric/record_method_option_param_self_test.l
  lyric-compiler/lyric/string_split_intrinsic_self_test.l
  lyric-compiler/lyric/impl_method_self_test.l
  lyric-compiler/lyric/byte_stringify_self_test.l
  lyric-compiler/lyric/format_builtin_self_test.l
  lyric-compiler/lyric/byte_erased_positions_self_test.l
  lyric-compiler/lyric/function_value_typing_self_test.l
  lyric-compiler/lyric/println_stringify_self_test.l
  lyric-compiler/lyric/println_extern_struct_dotnet_self_test.l
  lyric-compiler/lyric/byref_value_type_self_test.l
  lyric-compiler/lyric/byref_extern_struct_dotnet_self_test.l
  lyric-compiler/lyric/slice_func_elem_self_test.l
  lyric-compiler/lyric/slice_func_unit_elem_self_test.l
  lyric-compiler/lyric/slice_func_tolist_self_test.l
  lyric-compiler/lyric/closure_correctness_self_test.l
  lyric-compiler/lyric/lambda_gaps_batch_self_test.l
  lyric-compiler/lyric/nested_slice_for_jvm_self_test.l
  lyric-compiler/lyric/slice_string_self_test.l
  lyric-compiler/lyric/tuple_inbundle_generic_self_test.l
  lyric-compiler/lyric/generic_interface_self_test.l
)
st_errors=0
st_failed=()
for t in "${SELF_TESTS[@]}"; do
  src="$REPO_ROOT/$t"
  stem="$(basename "$t" .l)"
  tdir="$(dirname "$src")/.lyric-test"
  rm -f "$tdir/$stem.dll"
  if ! "$LYRIC_BIN" test --target dotnet "$src" >"$BUILD_DIR/ilverify-$stem.log" 2>&1; then
    echo "::group::$stem — lyric test failed"
    cat "$BUILD_DIR/ilverify-$stem.log"
    echo "::endgroup::"
    st_failed+=( "$stem:test-failed" )
    continue
  fi
  if [[ ! -f "$tdir/$stem.dll" ]]; then
    st_failed+=( "$stem:no-dll" )
    continue
  fi
  st_refs=()
  for d in "$tdir"/*.dll; do
    [[ "$d" == "$tdir/$stem.dll" ]] || st_refs+=( -r "$d" )
  done
  for d in "$SYSDIR"/*.dll; do st_refs+=( -r "$d" ); done
  out="$("$ILVERIFY" "$tdir/$stem.dll" "${st_refs[@]}" 2>&1 || true)"
  errlines="$(printf '%s\n' "$out" | grep '\[IL\]: Error' || true)"
  n="$(printf '%s\n' "$errlines" | grep -c '\[IL\]: Error' || true)"
  if [[ "$n" -gt 0 ]]; then
    echo "::group::$stem — $n ilverify error(s)"
    printf '%s\n' "$errlines" | sed 's/^/  /'
    echo "::endgroup::"
    st_errors=$((st_errors + n)); st_failed+=( "$stem:$n" )
  else
    echo "[ilverify] self-test $stem: OK"
  fi
done

echo ""
echo "[ilverify] ==== summary (consumer self-test DLLs) ===="
echo "[ilverify] self-tests verified          : ${#SELF_TESTS[@]}"
echo "[ilverify] ilverify errors (gate)       : $st_errors"

if [[ "$closure_ok" -eq 1 && "${#st_failed[@]}" -eq 0 ]]; then
  exit 0
fi
if [[ "${#st_failed[@]}" -gt 0 ]]; then
  echo "[ilverify] FAIL: self-test DLL verification failed:" >&2
  for fd in "${st_failed[@]}"; do echo "  - $fd" >&2; done
  echo "[ilverify] These are self-hosted MSIL emitter bugs in consumer code (see #7755)." >&2
fi
exit 1

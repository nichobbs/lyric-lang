#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# windows-native-tests.sh — the `--target native` suite on Windows x86-64
# (docs/67 G9, x86_64-pc-windows-msvc), run on a Windows host from Git Bash.
#
#   1. Builds lyric-rt with CMake, Ninja and clang and runs its C unit tests
#      (lyric_rt_test, lyric_win32_test, lyric_process_win32_test,
#      lyric_tls_test, lyric_parallel_test).
#   2. Runs the cross-target @test_module suites and the stdlib suites the
#      Linux native lane runs (scripts/ci/native-backend-self-tests.sh) with
#      `lyric test --target native`, and lyric-web's static-file suite (#8584).
#   3. Stages the compiler bundle beside lyric.exe and runs the
#      compiler-hosted native suites (`llvm_*_self_test.l` and friends, as
#      dotnet-target tests that codegen, link and run Windows executables),
#      the AddressSanitizer cases against the DLL-CRT `lyric_rt_md.lib`.
#      The suites that spawn `sh`, call pthreads directly or build `.so`
#      libraries stay Linux-only.
#   4. Builds and runs programs that check what is Windows-specific end to
#      end: the `.exe` output name, by-value records crossing to C under the
#      Microsoft x64 convention, UTF-8 console output and arguments, files
#      with non-ASCII names, the environment, child processes, sockets and
#      HTTPS over Schannel, and a panic's exit status.
#
# Needs clang and lld-link (an LLVM install) and the MSVC C runtime and
# Windows SDK (Visual Studio Build Tools), CMake and Ninja on PATH, and the
# .NET SDK for the compiler-hosted suites.
#
# Usage: LYRIC_BIN=path/to/lyric.exe bash scripts/ci/windows-native-tests.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${LYRIC_BIN:?set LYRIC_BIN to the lyric executable}"
triple="x86_64-pc-windows-msvc"
work="$(mktemp -d)"

echo "=== lyric-rt (CMake, Ninja, clang) ==="
rt_build="$work/lyric-rt"
cmake -S lyric-rt -B "$rt_build" -G Ninja -DCMAKE_C_COMPILER=clang -DCMAKE_BUILD_TYPE=Release
cmake --build "$rt_build"
ctest --test-dir "$rt_build" --output-on-failure
LYRIC_RT_WINDOWS_PATH="$(cygpath -m "$rt_build/lyric_rt.lib")"
LYRIC_RT_WINDOWS_MD_PATH="$(cygpath -m "$rt_build/lyric_rt_md.lib")"
export LYRIC_RT_WINDOWS_PATH LYRIC_RT_WINDOWS_MD_PATH

echo "=== cross-target suites (--target native) ==="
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
  lyric-compiler/lyric/inline_union_self_test.l \
  lyric-compiler/lyric/generic_ctor_open_arg_self_test.l \
  lyric-compiler/lyric/generic_ctor_widening_self_test.l \
  lyric-compiler/lyric/named_arg_eval_order_self_test.l \
  lyric-compiler/lyric/inout_receiver_self_test.l \
  lyric-compiler/lyric/inout_array_element_self_test.l \
  lyric-compiler/lyric/dot_named_byref_self_test.l \
  lyric-compiler/lyric/dot_named_primitive_self_test.l \
  lyric-compiler/lyric/type_qualified_method_self_test.l \
  lyric-compiler/lyric/protected_byref_self_test.l \
  lyric-compiler/lyric/inout_aliasing_self_test.l \
  lyric-compiler/lyric/byref_value_type_self_test.l \
  lyric-compiler/lyric/slice_func_elem_self_test.l \
  lyric-compiler/lyric/closure_correctness_self_test.l \
  lyric-compiler/lyric/hoisted_literal_shape_self_test.l \
  lyric-compiler/lyric/member_local_shadow_self_test.l \
  lyric-compiler/lyric/closure_shadow_self_test.l \
  lyric-compiler/lyric/literal_arg_shape_self_test.l \
  lyric-compiler/lyric/generic_closure_self_test.l \
  lyric-compiler/lyric/inout_self_param_self_test.l \
  lyric-compiler/lyric/propagate_ctor_operand_self_test.l \
  lyric-compiler/lyric/propagate_never_value_self_test.l \
  lyric-compiler/lyric/fixed_array_self_test.l \
  lyric-compiler/lyric/buffer_self_test.l \
  lyric-compiler/lyric/buffer_spawn_self_test.l \
  lyric-compiler/lyric/value_generic_record_self_test.l \
  lyric-compiler/lyric/value_generic_protected_self_test.l \
  lyric-compiler/lyric/dotted_generic_func_self_test.l \
  lyric-compiler/lyric/structural_equality_self_test.l \
  lyric-stdlib/tests/assert_panics_native_tests.l \
  lyric-compiler/lyric/interface_type_test_self_test.l \
  lyric-compiler/lyric/func_default_args_self_test.l \
  lyric-compiler/lyric/method_default_args_self_test.l \
  lyric-compiler/lyric/bench_alloc_self_test.l \
  lyric-compiler/lyric/tuple_expected_type_self_test.l \
  lyric-compiler/lyric/protected_iface_impl_self_test.l \
  lyric-compiler/lyric/generic_protected_self_test.l \
  lyric-compiler/lyric/generic_opaque_self_test.l \
  lyric-compiler/lyric/record_field_closure_self_test.l \
  lyric-compiler/lyric/explicit_type_args_self_test.l \
  lyric-compiler/lyric/protected_iface_impl_self_type_self_test.l \
  lyric-compiler/lyric/byte_native_self_test.l \
  lyric-compiler/lyric/string_concat_operand_self_test.l \
  lyric-compiler/lyric/nested_nullary_pattern_native_self_test.l ; do
  echo "--- $t"
  "$lyric_bin" test --target native "$t"
done

echo "=== stdlib suites (--target native) ==="
for t in \
  lyric-stdlib/tests/task_native_tests.l \
  lyric-stdlib/tests/cfg_target_os_native_tests.l \
  lyric-stdlib/tests/secure_random_native_tests.l \
  lyric-stdlib/tests/json_native_tests.l \
  lyric-stdlib/tests/json_value_tests.l \
  lyric-stdlib/tests/linalg_tests.l \
  lyric-stdlib/tests/try_catch_tests.l ; do
  echo "--- $t"
  "$lyric_bin" test --target native "$t"
done
"$lyric_bin" run --target native lyric-stdlib/tests/parse_tests.l

echo "=== lyric-web static files (--target native) ==="
"$lyric_bin" test --manifest lyric-web/lyric.toml --target native --no-default-features --features native \
  --suite Web.StaticFilesTests

echo "=== compiler-hosted native suites ==="
bash scripts/stage-selfhosted-compiler.sh "$lyric_bin" "$(dirname "$lyric_bin")/lib"
for t in \
  lyric-compiler/lyric/llvm_ir_self_test.l \
  lyric-compiler/lyric/llvm_codegen_self_test.l \
  lyric-compiler/lyric/llvm_heap_self_test.l \
  lyric-compiler/lyric/llvm_byvalue_record_self_test.l \
  lyric-compiler/lyric/llvm_inline_union_self_test.l \
  lyric-compiler/lyric/llvm_fixed_array_self_test.l \
  lyric-compiler/lyric/llvm_buffer_self_test.l \
  lyric-compiler/lyric/llvm_c_abi_self_test.l \
  lyric-compiler/lyric/bindgen_self_test.l \
  lyric-compiler/lyric/llvm_collections_self_test.l \
  lyric-compiler/lyric/llvm_tls_self_test.l \
  lyric-compiler/lyric/llvm_http_client_self_test.l \
  lyric-compiler/lyric/llvm_http_server_self_test.l \
  lyric-compiler/lyric/llvm_self_test_n3.l \
  lyric-compiler/lyric/llvm_self_test_n34.l \
  lyric-compiler/lyric/llvm_self_test_defer.l \
  lyric-compiler/lyric/llvm_opaque_self_test.l \
  lyric-compiler/lyric/llvm_enum_case_resolve_self_test.l \
  lyric-compiler/lyric/llvm_inout_self_test.l \
  lyric-compiler/lyric/llvm_project_self_test.l \
  lyric-compiler/lyric/cli_run_native_project_self_test.l \
  lyric-compiler/lyric/fixed_array_project_self_test.l \
  lyric-compiler/lyric/fixed_array_restored_self_test.l \
  lyric-compiler/lyric/native_dependency_self_test.l \
  lyric-compiler/lyric/native_string_normalize_panic_self_test.l \
  lyric-compiler/lyric/native_missing_stdlib_self_test.l \
  lyric-compiler/lyric/llvm_self_test_self_iface.l \
  lyric-compiler/lyric/llvm_self_test_impl_direct.l ; do
  echo "--- $t"
  LYRIC_LOAD_COMPILER=1 "$lyric_bin" test "$t"
done

echo "=== Windows end-to-end programs ==="
bash scripts/ci/windows-native-e2e.sh "$lyric_bin" "$work/e2e"

echo "=== panic recovery through prebuilt library archives (lld-link) ==="
LYRIC_BIN="$lyric_bin" bash scripts/ci/native-prebuilt-panic-e2e.sh

echo "=== library archive set ==="
LYRIC_BIN="$lyric_bin" bash scripts/ci/native-library-set-e2e.sh

echo "=== satellite publish ==="
LYRIC_BIN="$lyric_bin" bash scripts/ci/native-satellite-publish-e2e.sh

echo "Windows native suite passed"

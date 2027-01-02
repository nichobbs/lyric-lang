#!/usr/bin/env bash
# Run the self-hosted compiler `@test_module` corpus through `lyric test`.
#
#   scripts/ci/compiler-self-tests-batch.sh [--shard K/N]
#
# --shard K/N runs only the entries assigned to shard K of N (weight-balanced, see the sharding block below), so CI can split the
# corpus across parallel matrix jobs.
set -euo pipefail
SHARD_K=1
SHARD_N=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --shard)
      shard="${2:?--shard needs K/N}"
      if [[ "$shard" != */* ]]; then
        echo "::error::invalid --shard ${shard}; expected K/N with 1 <= K <= N" >&2
        exit 2
      fi
      SHARD_K="${shard%/*}"
      SHARD_N="${shard#*/}"
      shift 2
      ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if ! [[ "$SHARD_K" =~ ^[0-9]+$ && "$SHARD_N" =~ ^[0-9]+$ ]] || (( SHARD_N < 1 || SHARD_K < 1 || SHARD_K > SHARD_N )); then
  echo "::error::invalid --shard ${SHARD_K}/${SHARD_N}; expected K/N with 1 <= K <= N" >&2
  exit 2
fi
if [ ! -d .bootstrap/stage1 ] || [ ! -f .bootstrap/stage1/Lyric.Lyric.Cli.dll ]; then
  echo "::error::stage 1 bundle missing; skipping compiler self-tests"
  exit 1
fi
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping compiler self-tests"
  exit 1
fi
# cli_restore_self_test.l restores an NPM package with each package manager the
# `[npm.options] manager` setting accepts; npm ships with node, so pin the other
# two beside it.
npm_pm_tools="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-package-managers"
if [ ! -x "$npm_pm_tools/node_modules/.bin/pnpm" ] || [ ! -x "$npm_pm_tools/node_modules/.bin/yarn" ]; then
  mkdir -p "$npm_pm_tools"
  npm install --prefix "$npm_pm_tools" --no-audit --no-fund pnpm@10.28.0 yarn@1.22.22 >/dev/null
fi
export PATH="$npm_pm_tools/node_modules/.bin:$PATH"
# Sharding (--shard K/N).  Every entry (a self-test file, or an end-to-end script run after them) goes to one shard by weight, not
# round-robin: the round-robin split put the slow entries together (shard 1/2 reached its 60 minute limit while 2/2 took 34).
# WEIGHT is the measured seconds of an entry, the mean of CI runs 48994083952 and 49013665589 (entries of 10 seconds or more; a
# runner's speed moves an entry by up to a half between runs); any other entry weighs DEFAULT_WEIGHT.  To re-measure, take the
# time between consecutive `=== <entry> ===` lines of the job log (the shard prints its planned weight first).  Entries are placed heaviest first, each on the shard with the least weight so far (ties: the lower shard),
# so every shard computes the same assignment and every entry runs on exactly one of them.  `run_here` is an error for a name not
# listed in `selftest_files` or `e2e_entries`, so a new entry cannot be left out of the assignment.  Update a weight when an
# entry's runtime changes a lot.
DEFAULT_WEIGHT=5
declare -A WEIGHT=(
  [scripts/ci/msil-via-tir-e2e.sh]=758
  [scripts/ci/msil-via-tir-census.sh]=736
  [scripts/ci/release-contracts-e2e.sh]=202
  [scripts/ci/multi-file-package-merge-e2e.sh]=172
  [scripts/ci/restored-dependency-codegen-e2e.sh]=146
  [scripts/ci/stdlib-release-layout-e2e.sh]=40
  [scripts/ci/tool-pack-e2e.sh]=60
  [scripts/ci/range-refinement-e2e.sh]=126
  [scripts/ci/inout-receiver-e2e.sh]=122
  [scripts/ci/coverage-e2e.sh]=92
  [scripts/ci/project-package-import-reachability-e2e.sh]=83
  [scripts/ci/fixed-array-e2e.sh]=78
  [scripts/ci/test-package-merge-e2e.sh]=65
  [lyric-compiler/lyric/typechecker_self_test.l]=60
  [lyric-compiler/lyric/cli_build_self_test.l]=58
  [lyric-compiler/lyric/verifier_self_test.l]=58
  [scripts/ci/cfg-gated-test-items-e2e.sh]=55
  [scripts/ci/search-consumer-e2e.sh]=53
  [scripts/ci/value-generic-record-e2e.sh]=53
  [scripts/ci/msil-via-tir-project-e2e.sh]=52
  [scripts/ci/standalone-shape-e2e.sh]=50
  [lyric-compiler/lyric/cli_workspace_builder_self_test.l]=48
  [lyric-compiler/lyric/lsp_self_test.l]=48
  [scripts/ci/hoisted-callee-cross-package-e2e.sh]=46
  [scripts/ci/test-runner-project-mode-e2e.sh]=46
  [lyric-compiler/lyric/tir_build_self_test.l]=42
  [scripts/ci/unit-lambda-cross-package-e2e.sh]=38
  [lyric-compiler/lyric/contract_elaborator_self_test.l]=36
  [scripts/ci/println-stringify-e2e.sh]=36
  [lyric-compiler/lyric/restored_stdlib_async_self_test.l]=35
  [lyric-compiler/lyric/msil_stdlib_interfaces_self_test.l]=35
  [lyric-compiler/lyric/tir_mono_self_test.l]=35
  [lyric-compiler/lyric/package_merge_self_test.l]=34
  [lyric-compiler/lyric/plugin_expand_self_test.l]=34
  [scripts/ci/single-file-features-e2e.sh]=34
  [lyric-compiler/lyric/layers_self_test.l]=33
  [lyric-compiler/lyric/build_defines_self_test.l]=32
  [lyric-compiler/lyric/coverage_self_test.l]=32
  [lyric-compiler/lyric/jvm_lambda_iface_bundling_self_test.l]=32
  [lyric-compiler/lyric/jvm_trycatch_bridge_self_test.l]=32
  [lyric-compiler/lyric/plugin_manifest_self_test.l]=32
  [lyric-compiler/lyric/cli_copydll_self_test.l]=31
  [lyric-compiler/lyric/app_host_self_test.l]=30
  [lyric-compiler/lyric/cli_npm_shims_self_test.l]=30
  [lyric-compiler/lyric/cli_restore_self_test.l]=30
  [lyric-compiler/lyric/callsite_self_test.l]=30
  [lyric-compiler/lyric/derives_self_test.l]=30
  [lyric-compiler/lyric/iface_items_self_test.l]=30
  [lyric-compiler/lyric/lexer_self_test.l]=30
  [lyric-compiler/lyric/lint_self_test.l]=30
  [lyric-compiler/lyric/parser_self_test.l]=30
  [lyric-compiler/lyric/self_fields_self_test.l]=30
  [lyric-compiler/lyric/tir_await_hoist_self_test.l]=30
  [lyric-compiler/lyric/tir_erase_self_test.l]=30
  [lyric-compiler/lyric/tir_propagate_self_test.l]=30
  [lyric-compiler/lyric/version_self_test.l]=30
  [scripts/ci/overflow-profile-e2e.sh]=30
  [lyric-compiler/lyric/cfg_self_test.l]=29
  [lyric-compiler/lyric/pipeline_package_cycles_self_test.l]=29
  [lyric-compiler/lyric/cli_shared_self_test.l]=29
  [lyric-compiler/lyric/tir_unsigned_self_test.l]=29
  [lyric-compiler/lyric/annotation_meta_emit_self_test.l]=28
  [lyric-compiler/lyric/modechecker_self_test.l]=28
  [lyric-compiler/lyric/plugin_sdk_self_test.l]=28
  [lyric-compiler/lyric/tir_verify_self_test.l]=28
  [lyric-compiler/lyric/cli_layers_self_test.l]=27
  [lyric-compiler/lyric/native_image_self_test.l]=27
  [lyric-compiler/lyric/typechecker_extern_dedup_self_test.l]=27
  [lyric-compiler/lyric/iface_self_test.l]=26
  [lyric-compiler/lyric/iface_build_self_test.l]=26
  [lyric-compiler/lyric/iface_diff_self_test.l]=26
  [lyric-compiler/lyric/iface_template_self_test.l]=8
  [lyric-compiler/lyric/native_stdlib_cache_self_test.l]=26
  [lyric-compiler/lyric/tir_contracts_self_test.l]=26
  [lyric-compiler/lyric/class_reader_self_test.l]=25
  [lyric-compiler/lyric/cli_version_self_test.l]=25
  [lyric-compiler/lyric/manifest_self_test.l]=25
  [lyric-compiler/lyric/test_synth_self_test.l]=25
  [lyric-compiler/lyric/fmt_self_test.l]=24
  [lyric-compiler/lyric/generator/generator_self_test.l]=24
  [lyric-compiler/lyric/jvm_impl_extern_class_self_test.l]=24
  [lyric-compiler/lyric/tir_loops_self_test.l]=24
  [lyric-compiler/lyric/verifier_records_self_test.l]=24
  [scripts/ci/enum-package-order-e2e.sh]=24
  [scripts/ci/module-val-init-e2e.sh]=40
  [lyric-compiler/jvm/tir_lower_names_jvm_self_test.l]=22
  [lyric-compiler/lyric/cli_publish_self_test.l]=22
  [lyric-compiler/lyric/default_overload_diag_self_test.l]=22
  [lyric-compiler/lyric/doc_self_test.l]=22
  [lyric-compiler/lyric/restored_packages_self_test.l]=22
  [lyric-compiler/lyric/verifier_iface_self_test.l]=22
  [scripts/ci/interface-embed-e2e.sh]=22
  [scripts/ci/jvm-imported-iface-impl-e2e.sh]=21
  [scripts/ci/public-api-diff-e2e.sh]=17
  [scripts/ci/nullable-ilverify.sh]=15
  [scripts/ci/msil-via-tir-restored-e2e.sh]=16
  [scripts/ci/msil-via-tir-erased-member-e2e.sh]=16
  [scripts/ci/msil-via-tir-restored-overload-e2e.sh]=16
  [scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh]=16
  [scripts/ci/msil-via-tir-restored-byref-e2e.sh]=16
  [scripts/ci/derive-json-cross-package-jvm-e2e.sh]=13
  [scripts/ci/byte-println-e2e.sh]=12
  [scripts/ci/collection-surface-e2e.sh]=10
  [scripts/ci/diag-origin-collision-e2e.sh]=8
  [scripts/ci/stdlib-parse-error-e2e.sh]=6
  [scripts/ci/program-args-e2e.sh]=12
  [scripts/ci/facade-pattern-e2e.sh]=8
  [scripts/ci/opaque-impl-jvm-e2e.sh]=8
  [scripts/ci/protected-default-args-restored-e2e.sh]=10
  [scripts/ci/extension-alias-e2e.sh]=10
  [scripts/ci/build-output-name-e2e.sh]=8
  [scripts/ci/unsigned-spec-aliased-import-e2e.sh]=14
  [scripts/ci/git-dep-e2e.sh]=14
  [scripts/ci/nuget-extern-upcast-e2e.sh]=20
  [scripts/ci/generic-char-e2e.sh]=12
  [scripts/ci/generic-opaque-restored-e2e.sh]=10
  [scripts/ci/dotted-method-collision-e2e.sh]=10
  [scripts/ci/template-restored-e2e.sh]=20
  [scripts/ci/msil-impl-inherits-foreign-e2e.sh]=40
  [scripts/ci/package-cycle-e2e.sh]=6
  [scripts/ci/reexported-iface-impl-e2e.sh]=12
  [scripts/ci/foreign-impl-e2e.sh]=40
  [scripts/ci/cross-package-generics-e2e.sh]=10
)
selftest_files=(
  lyric-compiler/lyric/lexer_self_test.l
  lyric-compiler/lyric/parser_self_test.l
  lyric-compiler/lyric/typechecker_self_test.l
  lyric-compiler/lyric/nullable_option_self_test.l
  lyric-compiler/lyric/import_head_self_test.l
  lyric-compiler/lyric/bounded_generic_ops_self_test.l
  lyric-compiler/lyric/generic_default_named_self_test.l
  lyric-compiler/lyric/open_alias_self_test.l
  lyric-compiler/lyric/generic_overload_arity_self_test.l
  lyric-compiler/lyric/explicit_type_args_checked_self_test.l
  lyric-compiler/lyric/interface_method_generic_self_test.l
  lyric-compiler/lyric/generic_interface_self_test.l
  lyric-compiler/lyric/self_join_self_test.l
  lyric-compiler/lyric/method_generic_self_test.l
  lyric-compiler/lyric/open_receiver_self_test.l
  lyric-compiler/lyric/extern_iter_self_test.l
  lyric-compiler/lyric/generic_member_stdlib_native_self_test.l
  lyric-compiler/lyric/generic_member_calls_self_test.l
  lyric-compiler/lyric/generic_member_calls_std_self_test.l
  lyric-compiler/lyric/generic_impl_self_test.l
  lyric-compiler/lyric/generic_protected_calls_self_test.l
  lyric-compiler/lyric/modechecker_self_test.l
  lyric-compiler/lyric/contract_elaborator_self_test.l
  lyric-compiler/lyric/contract_generic_call_self_test.l
  lyric-compiler/lyric/contract_fall_off_ensures_self_test.l
  lyric-compiler/lyric/module_val_destructure_self_test.l
  lyric-compiler/lyric/cfg_self_test.l
  lyric-compiler/lyric/cfg_single_file_self_test.l
  lyric-compiler/lyric/pipeline_package_cycles_self_test.l
  lyric-compiler/lyric/package_merge_self_test.l
  lyric-compiler/lyric/lint_self_test.l
  lyric-compiler/lyric/build_defines_self_test.l
  lyric-compiler/lyric/native_stdlib_cache_self_test.l
  lyric-compiler/lyric/callsite_self_test.l
  lyric-compiler/lyric/derives_self_test.l
  lyric-compiler/lyric/result_generic_specialization_self_test.l
  lyric-compiler/lyric/alias_impl_self_test.l
  lyric-compiler/lyric/protected_iface_impl_self_test.l
  lyric-compiler/lyric/generic_protected_self_test.l
  lyric-compiler/lyric/generic_opaque_self_test.l
  lyric-compiler/lyric/config_block_no_env_import_self_test.l
  lyric-compiler/lyric/config_override_self_test.l
  lyric-compiler/lyric/protected_iface_impl_contracts_self_test.l
  lyric-compiler/lyric/protected_iface_impl_self_type_self_test.l
  lyric-compiler/lyric/quantifier_ident_self_test.l
  lyric-compiler/lyric/range_subtype_self_test.l
  lyric-compiler/lyric/fmt_self_test.l
  lyric-compiler/lyric/async_generator_self_test.l
  lyric-compiler/lyric/generator_closure_var_capture_self_test.l
  lyric-compiler/lyric/generator_for_loop_self_test.l
  lyric-compiler/lyric/tuple_pattern_binding_self_test.l
  lyric-compiler/lyric/generator_element_type_self_test.l
  lyric-compiler/lyric/generator_callee_resolution_self_test.l
  lyric-compiler/lyric/local_union_case_shadow_self_test.l
  lyric-compiler/lyric/generator_control_flow_self_test.l
  lyric-compiler/lyric/generator_control_flow_dotnet_self_test.l
  lyric-compiler/lyric/generator_dispose_self_test.l
  lyric-compiler/lyric/for_loop_dispose_enumerable_self_test.l
  lyric-compiler/lyric/for_loop_dispose_extern_self_test.l
  lyric-compiler/lyric/async_for_loop_suspend_self_test.l
  lyric-compiler/lyric/async_match_suspend_self_test.l
  lyric-compiler/lyric/method_default_args_self_test.l
  lyric-compiler/lyric/default_overload_self_test.l
  lyric-compiler/lyric/covariant_conversion_self_test.l
  lyric-compiler/lyric/default_overload_diag_self_test.l
  lyric-compiler/lyric/method_default_widening_self_test.l
  lyric-compiler/lyric/erased_receiver_narrowing_self_test.l
  lyric-compiler/lyric/erased_receiver_narrowing_dotnet_self_test.l
  lyric-compiler/lyric/unannotated_list_result_self_test.l
  lyric-compiler/lyric/class_encoding_self_test.l
  lyric-compiler/lyric/hof_type_propagation_self_test.l
  lyric-compiler/lyric/typechecker_extern_dedup_self_test.l
  lyric-compiler/lyric/union_case_collision_self_test.l
  lyric-compiler/lyric/generic_extern_self_test.l
  lyric-compiler/lyric/generic_extern_methodspec_self_test.l
  lyric-compiler/lyric/generic_extern_param_self_test.l
  lyric-compiler/lyric/auto_ffi_generic_setter_self_test.l
  lyric-compiler/lyric/extern_upcast_self_test.l
  lyric-compiler/lyric/enum_msil_self_test.l
  lyric-compiler/lyric/annotation_meta_emit_self_test.l
  lyric-compiler/lyric/restored_packages_self_test.l
  lyric-compiler/lyric/restored_stdlib_async_self_test.l
  lyric-compiler/lyric/msil_stdlib_interfaces_self_test.l
  lyric-compiler/lyric/test_synth_self_test.l
  lyric-compiler/lyric/coverage_self_test.l
  lyric-compiler/lyric/manifest_self_test.l
  lyric-compiler/lyric/satellites_self_test.l
  lyric-compiler/lyric/layers_self_test.l
  lyric-compiler/lyric/cli_restore_self_test.l
  lyric-compiler/lyric/cli_npm_shims_self_test.l
  lyric-compiler/lyric/cli_version_self_test.l
  lyric-compiler/lyric/version_self_test.l
  lyric-compiler/lyric/cli_workspace_builder_self_test.l
  lyric-compiler/lyric/cli_build_self_test.l
  lyric-compiler/lyric/cli_layers_self_test.l
  lyric-compiler/lyric/native_image_self_test.l
  lyric-compiler/lyric/cli_shared_self_test.l
  lyric-compiler/lyric/cli_copydll_self_test.l
  lyric-compiler/lyric/cli_publish_self_test.l
  lyric-compiler/lyric/verifier_self_test.l
  lyric-compiler/lyric/verifier_records_self_test.l
  lyric-compiler/lyric/return_list_literal_self_test.l
  lyric-compiler/lyric/closure_unannotated_result_self_test.l
  lyric-compiler/lyric/lambda_field_ctor_arg_self_test.l
  lyric-compiler/lyric/closure_correctness_self_test.l
  lyric-compiler/lyric/closure_var_capture_self_test.l
  lyric-compiler/jvm/slice_byte_jvm_self_test.l
  lyric-compiler/jvm/slice_prims_jvm_self_test.l
  lyric-compiler/lyric/closure_captured_var_byref_self_test.l
  lyric-compiler/lyric/closure_shadow_self_test.l
  lyric-compiler/lyric/lambda_gaps_batch_self_test.l
  lyric-compiler/lyric/generic_closure_self_test.l
  lyric-compiler/lyric/inout_receiver_self_test.l
  lyric-compiler/lyric/inout_receiver_closure_self_test.l
  lyric-compiler/lyric/inout_array_element_self_test.l
  lyric-compiler/lyric/dot_named_byref_self_test.l
  lyric-compiler/lyric/dot_named_receivers_self_test.l
  lyric-compiler/lyric/dot_named_primitive_self_test.l
  lyric-compiler/lyric/type_qualified_method_self_test.l
  lyric-compiler/lyric/member_local_shadow_self_test.l
  lyric-compiler/lyric/member_local_shadow_panics_self_test.l
  lyric-compiler/lyric/self_fields_self_test.l
  lyric-compiler/lyric/propagate_ctor_operand_self_test.l
  lyric-compiler/lyric/propagate_never_value_self_test.l
  lyric-compiler/lyric/propagate_ctor_operand_try_self_test.l
  lyric-compiler/lyric/protected_byref_self_test.l
  lyric-compiler/lyric/inout_aliasing_self_test.l
  lyric-compiler/lyric/inout_aliasing_closure_self_test.l
  lyric-compiler/lyric/inout_loop_cache_self_test.l
  lyric-compiler/lyric/hoisted_literal_shape_self_test.l
  lyric-compiler/lyric/literal_arg_shape_self_test.l
  lyric-compiler/lyric/inout_array_element_try_self_test.l
  lyric-compiler/lyric/compiler_bugs_3502_3505_3547_self_test.l
  lyric-compiler/lyric/method_closure_var_capture_self_test.l
  lyric-compiler/lyric/nested_lambda_var_capture_self_test.l
  lyric-compiler/lyric/generic_record_var_field_self_test.l
  lyric-compiler/lyric/func_val_local_rettype_self_test.l
  lyric-compiler/lyric/extern_delegate_value_dotnet_self_test.l
  lyric-compiler/lyric/bare_func_ref_self_test.l
  lyric-compiler/lyric/unit_func_ref_action_self_test.l
  lyric-compiler/lyric/inout_self_param_self_test.l
  lyric-compiler/lyric/union_named_arg_order_self_test.l
  lyric-compiler/lyric/impl_self_spelling_self_test.l
  lyric-compiler/lyric/local_as_pattern_self_test.l
  lyric-compiler/lyric/record_method_option_param_self_test.l
  lyric-compiler/lyric/string_split_intrinsic_self_test.l
  lyric-compiler/lyric/qualified_enum_case_self_test.l
  lyric-compiler/lyric/qualified_union_case_self_test.l
  lyric-compiler/lyric/slice_append_widening_self_test.l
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
  lyric-compiler/lyric/overflow_self_test.l
  lyric-compiler/lyric/overflow_panic_self_test.l
  lyric-compiler/lyric/fixed_array_self_test.l
  lyric-compiler/lyric/value_generic_record_self_test.l
  lyric-compiler/lyric/value_generic_protected_self_test.l
  lyric-compiler/lyric/dotted_generic_func_self_test.l
  lyric-compiler/lyric/structural_equality_self_test.l
  lyric-compiler/lyric/interface_type_test_self_test.l
  lyric-compiler/lyric/structural_equality_collections_self_test.l
  lyric-compiler/lyric/stdlib_parity_self_test.l
  lyric-compiler/lyric/fixed_array_panic_self_test.l
  lyric-compiler/lyric/buffer_self_test.l
  lyric-compiler/lyric/buffer_elems_self_test.l
  lyric-compiler/lyric/buffer_panic_self_test.l
  lyric-compiler/lyric/buffer_spawn_self_test.l
  lyric-compiler/lyric/bench_alloc_self_test.l
  lyric-compiler/lyric/record_eq_self_test.l
  lyric-compiler/lyric/task_shadow_self_test.l
  lyric-compiler/lyric/task_kernel_record_self_test.l
  lyric-compiler/lyric/byvalue_record_self_test.l
  lyric-compiler/lyric/unit_value_self_test.l
  lyric-compiler/lyric/inline_union_self_test.l
  lyric-compiler/lyric/byte_stringify_self_test.l
  lyric-compiler/lyric/byte_arithmetic_self_test.l
  lyric-compiler/lyric/string_concat_operand_self_test.l
  lyric-compiler/lyric/option_match_self_test.l
  lyric-compiler/lyric/format_builtin_self_test.l
  lyric-compiler/lyric/byte_erased_positions_self_test.l
  lyric-compiler/lyric/function_value_typing_self_test.l
  lyric-compiler/lyric/byref_value_type_self_test.l
  lyric-compiler/lyric/byref_extern_struct_dotnet_self_test.l
  lyric-compiler/lyric/slice_func_elem_self_test.l
  lyric-compiler/lyric/slice_func_unit_elem_self_test.l
  lyric-compiler/lyric/slice_func_tolist_self_test.l
  lyric-compiler/lyric/jvm_erased_types_self_test.l
  lyric-compiler/lyric/println_stringify_self_test.l
  lyric-compiler/lyric/structural_tostring_self_test.l
  lyric-compiler/lyric/println_extern_struct_dotnet_self_test.l
  lyric-compiler/lyric/pconstructor_typed_binding_self_test.l
  lyric-compiler/lyric/nested_constructor_pattern_self_test.l
  lyric-compiler/lyric/tuple_nullary_case_self_test.l
  lyric-compiler/lyric/tuple_inbundle_generic_self_test.l
  lyric-compiler/lyric/record_omitted_default_self_test.l
  lyric-compiler/lyric/slice_byte_lambda_arg_self_test.l
  lyric-compiler/lyric/app_host_self_test.l
  lyric-compiler/lyric/class_reader_self_test.l
  lyric-compiler/lyric/jvm_lambda_iface_bundling_self_test.l
  lyric-compiler/lyric/generator/generator_self_test.l
  lyric-compiler/lyric/plugin_expand_self_test.l
  lyric-compiler/lyric/plugin_codec_self_test.l
  lyric-compiler/lyric/plugin_manifest_self_test.l
  lyric-compiler/lyric/plugin_sdk_self_test.l
  lyric-compiler/lyric/jvm_trycatch_bridge_self_test.l
  lyric-compiler/lyric/jvm_impl_extern_class_self_test.l
  lyric-compiler/jvm/static_type_recovery_jvm_self_test.l
  lyric-compiler/jvm/propagate_dot_named_bind_jvm_self_test.l
  lyric-compiler/jvm/match_return_defer_jvm_self_test.l
  lyric-compiler/jvm/tir_lower_names_jvm_self_test.l
  lyric-compiler/jvm/zip_self_test.l
  lyric-compiler/lyric/tir_mono_self_test.l
  lyric-compiler/lyric/tir_build_self_test.l
  lyric-compiler/lyric/tir_verify_self_test.l
  lyric-compiler/lyric/tir_contracts_self_test.l
  lyric-compiler/lyric/tir_erase_self_test.l
  lyric-compiler/lyric/tir_loops_self_test.l
  lyric-compiler/lyric/tir_propagate_self_test.l
  lyric-compiler/lyric/tir_unsigned_self_test.l
  lyric-compiler/lyric/tir_await_hoist_self_test.l
  lyric-compiler/lyric/iface_self_test.l
  lyric-compiler/lyric/iface_build_self_test.l
  lyric-compiler/lyric/iface_diff_self_test.l
  lyric-compiler/lyric/iface_template_self_test.l
  lyric-compiler/msil/linkage_self_test.l
  lyric-compiler/msil/custom_attr_order_self_test.l
  lyric-compiler/jvm/linkage_jvm_self_test.l
  lyric-compiler/lyric/iface_items_self_test.l
  lyric-compiler/lyric/restored_checker_items_self_test.l
  lyric-compiler/lyric/jvm_restored_instance_self_test.l
  lyric-compiler/lyric/verifier_iface_self_test.l
  lyric-compiler/lyric/enum_union_case_self_test.l
  lyric-compiler/lyric/list_tolist_self_test.l
  lyric-compiler/lyric/mixed_overload_self_test.l
  lyric-compiler/lyric/lsp_self_test.l
  lyric-compiler/lyric/doc_self_test.l
  lyric-compiler/lyric/inbundle_generic_method_typevar_default_self_test.l
  lyric-compiler/lyric/generic_method_body_typevar_self_test.l
  lyric-compiler/lyric/impl_generic_target_self_test.l
  lyric-compiler/lyric/unsigned_typed_ops_self_test.l
  lyric-compiler/lyric/unsigned_literal_max_self_test.l
  lyric-compiler/lyric/signed_literal_suffix_range_self_test.l
)
e2e_entries=(
  scripts/ci/msil-impl-inherits-foreign-e2e.sh
  scripts/ci/seed-built-dependency-e2e.sh
  scripts/ci/built-against-e2e.sh
  scripts/ci/cfg-gated-test-items-e2e.sh
  scripts/ci/test-runner-project-mode-e2e.sh
  scripts/ci/monad-unknown-member-negative-test.sh
  scripts/ci/test-package-merge-e2e.sh
  scripts/ci/coverage-e2e.sh
  scripts/ci/distinct-factory-import-e2e.sh
  scripts/ci/project-package-import-reachability-e2e.sh
  scripts/ci/derive-json-cross-package-jvm-e2e.sh
  scripts/ci/byte-println-e2e.sh
  scripts/ci/collection-surface-e2e.sh
  scripts/ci/diag-origin-collision-e2e.sh
  scripts/ci/stdlib-parse-error-e2e.sh
  scripts/ci/program-args-e2e.sh
  scripts/ci/facade-pattern-e2e.sh
  scripts/ci/opaque-impl-jvm-e2e.sh
  scripts/ci/protected-default-args-restored-e2e.sh
  scripts/ci/extension-alias-e2e.sh
  scripts/ci/build-output-name-e2e.sh
  scripts/ci/unsigned-spec-aliased-import-e2e.sh
  scripts/ci/git-dep-e2e.sh
  scripts/ci/nuget-extern-upcast-e2e.sh
  scripts/ci/msil-via-tir-e2e.sh
  scripts/ci/msil-via-tir-census.sh
  scripts/ci/msil-via-tir-project-e2e.sh
  scripts/ci/msil-via-tir-restored-e2e.sh
  scripts/ci/msil-via-tir-erased-member-e2e.sh
  scripts/ci/msil-via-tir-restored-overload-e2e.sh
  scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh
  scripts/ci/msil-via-tir-restored-byref-e2e.sh
  scripts/ci/overflow-profile-e2e.sh
  scripts/ci/release-contracts-e2e.sh
  scripts/ci/standalone-shape-e2e.sh
  scripts/ci/fixed-array-e2e.sh
  scripts/ci/range-refinement-e2e.sh
  scripts/ci/value-generic-record-e2e.sh
  scripts/ci/generic-char-e2e.sh
  scripts/ci/inout-receiver-e2e.sh
  scripts/ci/restored-dependency-codegen-e2e.sh
  scripts/ci/stdlib-release-layout-e2e.sh
  scripts/ci/tool-pack-e2e.sh
  scripts/ci/unit-lambda-cross-package-e2e.sh
  scripts/ci/generic-opaque-restored-e2e.sh
  scripts/ci/dotted-method-collision-e2e.sh
  scripts/ci/template-restored-e2e.sh
  scripts/ci/package-cycle-e2e.sh
  scripts/ci/reexported-iface-impl-e2e.sh
  scripts/ci/foreign-impl-e2e.sh
  scripts/ci/cross-package-generics-e2e.sh
  scripts/ci/search-consumer-e2e.sh
  scripts/ci/println-stringify-e2e.sh
  scripts/ci/multi-file-package-merge-e2e.sh
  scripts/ci/enum-package-order-e2e.sh
  scripts/ci/module-val-init-e2e.sh
  scripts/ci/jvm-imported-iface-impl-e2e.sh
  scripts/ci/interface-embed-e2e.sh
  scripts/ci/hoisted-callee-cross-package-e2e.sh
  scripts/ci/single-file-features-e2e.sh
  scripts/ci/cli-args-e2e.sh
  scripts/ci/public-api-diff-e2e.sh
  scripts/ci/publish-stability-e2e.sh
  scripts/ci/nullable-ilverify.sh
)
declare -A SHARD_OF
declare -a SHARD_LOAD
for ((i = 0; i < SHARD_N; i++)); do SHARD_LOAD[i]=0; done
while read -r wt name; do
  best=0
  for ((i = 1; i < SHARD_N; i++)); do
    if (( SHARD_LOAD[i] < SHARD_LOAD[best] )); then best=$i; fi
  done
  SHARD_OF["$name"]=$((best + 1))
  SHARD_LOAD[best]=$((SHARD_LOAD[best] + wt))
done < <(for e in "${selftest_files[@]}" "${e2e_entries[@]}"; do echo "${WEIGHT[$e]:-$DEFAULT_WEIGHT} $e"; done | sort -k1,1nr -k2,2)
run_here() {
  local shard="${SHARD_OF[$1]:-}"
  if [[ -z "$shard" ]]; then
    echo "::error::$1 is not in selftest_files or e2e_entries of compiler-self-tests-batch.sh" >&2
    exit 2
  fi
  [[ "$shard" == "$SHARD_K" ]]
}
echo "Shard ${SHARD_K}/${SHARD_N}: planned weight ${SHARD_LOAD[SHARD_K - 1]}s of ${SHARD_LOAD[*]}"
ran=""
for t in "${selftest_files[@]}"; do
  if ! run_here "$t"; then
    continue
  fi
  echo "=== $t ==="
  bash scripts/ci-retry-on-signal.sh "$lyric_bin" test "$t"
  ran="$ran $t"
done
# #7481: `@cfg` on individual `test`/`property` items, end to end through the
# CLI (manifest + single-file, dotnet + jvm; this job has Java 21).  Sharded
# like one more corpus entry so exactly one shard runs it.
if run_here "scripts/ci/seed-built-dependency-e2e.sh"; then
  echo "=== scripts/ci/seed-built-dependency-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/seed-built-dependency-e2e.sh
  ran="$ran scripts/ci/seed-built-dependency-e2e.sh"
fi
if run_here "scripts/ci/msil-impl-inherits-foreign-e2e.sh"; then
  echo "=== scripts/ci/msil-impl-inherits-foreign-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-impl-inherits-foreign-e2e.sh
  ran="$ran scripts/ci/msil-impl-inherits-foreign-e2e.sh"
fi
if run_here "scripts/ci/cfg-gated-test-items-e2e.sh"; then
  echo "=== scripts/ci/cfg-gated-test-items-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/cfg-gated-test-items-e2e.sh
  ran="$ran cfg-gated-test-items-e2e"
fi
# #8648: project-mode `lyric test` --suite/--filter selection and the shared
# library build entries link against (dotnet), through the CLI.
if run_here "scripts/ci/test-runner-project-mode-e2e.sh"; then
  echo "=== scripts/ci/test-runner-project-mode-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/test-runner-project-mode-e2e.sh
  ran="$ran test-runner-project-mode-e2e"
fi
# #8472: a bare unknown member of Result/Option is a compile-time T0113 (the
# `r.mapErr { ... }` mistake), checked through the CLI.
if run_here "scripts/ci/monad-unknown-member-negative-test.sh"; then
  echo "=== scripts/ci/monad-unknown-member-negative-test.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/monad-unknown-member-negative-test.sh
  ran="$ran monad-unknown-member-negative-test"
fi
# #678: a `@test_module` merged into the package it declares (non-`pub` access)
# and `lyric test --doctests`, manifest + single-file, both targets (this job has
# Java 21, same precedent as the e2e scripts above).
if run_here "scripts/ci/test-package-merge-e2e.sh"; then
  echo "=== scripts/ci/test-package-merge-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/test-package-merge-e2e.sh
  ran="$ran test-package-merge-e2e"
fi
# #5294: `lyric test --coverage` reports exact lines on both targets, enforces
# `--min-coverage`, and refuses native (this job has Java 21, same precedent as
# the e2e scripts above).
if run_here "scripts/ci/coverage-e2e.sh"; then
  echo "=== scripts/ci/coverage-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/coverage-e2e.sh
  ran="$ran coverage-e2e"
fi
# #7548: package-qualified distinct-factory call (`Pkg.Type.tryFrom(x)`),
# both targets (this job already has Java 21, same as cfg-gated-test-items-e2e.sh).
if run_here "scripts/ci/distinct-factory-import-e2e.sh"; then
  echo "=== scripts/ci/distinct-factory-import-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/distinct-factory-import-e2e.sh
  ran="$ran distinct-factory-import-e2e"
fi
# #7583: an unimported qualified reference into another PROJECT package
# (value read / type annotation / call) must report T0020 on BOTH targets in
# a multi-package manifest build, and the imported forms must still build
# and run correctly (this job has Java 21, same precedent as the two e2e
# scripts above).
if run_here "scripts/ci/project-package-import-reachability-e2e.sh"; then
  echo "=== scripts/ci/project-package-import-reachability-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/project-package-import-reachability-e2e.sh
  ran="$ran project-package-import-reachability-e2e"
fi
# #7502: a @generate(Json) record's derive-synthesised `fromJson` called
# from a DIFFERENT project package, on both targets (this job has Java 21,
# same precedent as the e2e scripts above).
if run_here "scripts/ci/derive-json-cross-package-jvm-e2e.sh"; then
  echo "=== scripts/ci/derive-json-cross-package-jvm-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/derive-json-cross-package-jvm-e2e.sh
  ran="$ran derive-json-cross-package-jvm-e2e"
fi
# #7852: the text `println(<Byte>)` writes, both targets (this job has Java
# 21, same precedent as the e2e scripts above).
if run_here "scripts/ci/byte-println-e2e.sh"; then
  echo "=== scripts/ci/byte-println-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/byte-println-e2e.sh
  ran="$ran byte-println-e2e"
fi
# #8930, #8985: every member the checker lists for List, Map and Set lowers on dotnet and the JVM (native runs from
# native-backend-self-tests.sh).
if run_here "scripts/ci/collection-surface-e2e.sh"; then
  echo "=== scripts/ci/collection-surface-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/collection-surface-e2e.sh dotnet jvm
  ran="$ran collection-surface-e2e"
fi
# #10307: a restored package built against another surface of a dependency warns W0044.
if run_here "scripts/ci/built-against-e2e.sh"; then
  echo "=== scripts/ci/built-against-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/built-against-e2e.sh
  ran="$ran built-against-e2e"
fi
# #9271: an error in one package is not reported as another package's generated code (dotnet and the JVM).
if run_here "scripts/ci/diag-origin-collision-e2e.sh"; then
  echo "=== scripts/ci/diag-origin-collision-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/diag-origin-collision-e2e.sh dotnet jvm
  ran="$ran diag-origin-collision-e2e"
fi
# #10190: a parse error in a stdlib source is its own P-code on dotnet (a project package) and the JVM (native runs from native-backend-self-tests.sh).
if run_here "scripts/ci/stdlib-parse-error-e2e.sh"; then
  echo "=== scripts/ci/stdlib-parse-error-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/stdlib-parse-error-e2e.sh dotnet jvm
  ran="$ran stdlib-parse-error-e2e"
fi
# #9378: `Std.Environment.args()` is the program's own arguments on dotnet and the JVM, through `lyric run` and the
# built artifact (native runs it from native-backend-self-tests.sh).
if run_here "scripts/ci/program-args-e2e.sh"; then
  echo "=== scripts/ci/program-args-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/program-args-e2e.sh
  ran="$ran program-args-e2e"
fi
# #9037: a git dependency is restored and then linked by `lyric run` (dotnet and the JVM; native runs from
# native-backend-self-tests.sh).
if run_here "scripts/ci/git-dep-e2e.sh"; then
  echo "=== scripts/ci/git-dep-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/git-dep-e2e.sh dotnet jvm
  ran="$ran git-dep-e2e"
fi
# #10221: an extern type from one NuGet assembly converts to its base class from another.
if run_here "scripts/ci/nuget-extern-upcast-e2e.sh"; then
  echo "=== scripts/ci/nuget-extern-upcast-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/nuget-extern-upcast-e2e.sh
  ran="$ran nuget-extern-upcast-e2e"
fi
# #9141: a union case pattern through a `pub use` facade alias (dotnet and the JVM).
if run_here "scripts/ci/facade-pattern-e2e.sh"; then
  echo "=== scripts/ci/facade-pattern-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/facade-pattern-e2e.sh
  ran="$ran facade-pattern-e2e"
fi
# #9038: `impl Interface for <opaque type>` on the JVM.
if run_here "scripts/ci/opaque-impl-jvm-e2e.sh"; then
  echo "=== scripts/ci/opaque-impl-jvm-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/opaque-impl-jvm-e2e.sh
  ran="$ran opaque-impl-jvm-e2e"
fi
# D1530, #9071: an extension of a package imported under an alias is bound by a method call.
if run_here "scripts/ci/extension-alias-e2e.sh"; then
  echo "=== scripts/ci/extension-alias-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/extension-alias-e2e.sh
  ran="$ran extension-alias-e2e"
fi
# D1531, #9342: `-o` names the file, the assembly keeps the manifest's name.
if run_here "scripts/ci/build-output-name-e2e.sh"; then
  echo "=== scripts/ci/build-output-name-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/build-output-name-e2e.sh
  ran="$ran build-output-name-e2e"
fi
# #8020: an unsigned specialisation of a generic that uses aliased and renamed imports re-checks in its own scope.
if run_here "scripts/ci/unsigned-spec-aliased-import-e2e.sh"; then
  echo "=== scripts/ci/unsigned-spec-aliased-import-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/unsigned-spec-aliased-import-e2e.sh
  ran="$ran unsigned-spec-aliased-import-e2e"
fi
# #8100: a protected entry and function called with a default omitted from another package.
if run_here "scripts/ci/protected-default-args-restored-e2e.sh"; then
  echo "=== scripts/ci/protected-default-args-restored-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/protected-default-args-restored-e2e.sh
  ran="$ran protected-default-args-restored-e2e"
fi
# docs/70 phase 4c, D961: the MSIL backend lowers the functions TIR covers; the same fixtures built with and
# without --via-tir print the same output, with the expected census.
if run_here "scripts/ci/msil-via-tir-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-e2e.sh
  ran="$ran msil-via-tir-e2e"
fi
# docs/70 phase 4c, D1118: every ecosystem library built with the TIR lowering on; the report ends with the distinct fallback
# reasons and their counts (report-only: a build that fails only with the switch on is an error).
if run_here "scripts/ci/msil-via-tir-census.sh"; then
  echo "=== scripts/ci/msil-via-tir-census.sh (fallback report) ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-fallback-report.sh scripts/ci/msil-via-tir-census.sh
  ran="$ran msil-via-tir-census"
fi
# docs/70 phase 4c, D975: a two-package project, instances of one package's generics called from the other.
if run_here "scripts/ci/msil-via-tir-project-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-project-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-project-e2e.sh
  ran="$ran msil-via-tir-project-e2e"
fi
# docs/70 phase 5b part 4, D1348-D1349: a restored package's generic records, generic interfaces and carried generics, lowered from TIR.
if run_here "scripts/ci/msil-via-tir-restored-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-restored-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-restored-e2e.sh
  ran="$ran msil-via-tir-restored-e2e"
fi
# docs/70 phase 4c part 33, D1485: a strict package builds no erased member for a method with type parameters of its own.
if run_here "scripts/ci/msil-via-tir-erased-member-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-erased-member-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-erased-member-e2e.sh
  ran="$ran msil-via-tir-erased-member-e2e"
fi

if run_here "scripts/ci/msil-via-tir-restored-overload-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-restored-overload-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-restored-overload-e2e.sh
  ran="$ran msil-via-tir-restored-overload-e2e"
fi

# docs/70 phase 4c part 34, D1492: a strict package calls the methods of a restored value-generic record and union.
if run_here "scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh
  ran="$ran msil-via-tir-restored-valuegeneric-e2e"
fi

# D1491: a strict package calls the by-reference members of a restored generic record.
if run_here "scripts/ci/msil-via-tir-restored-byref-e2e.sh"; then
  echo "=== scripts/ci/msil-via-tir-restored-byref-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/msil-via-tir-restored-byref-e2e.sh
  ran="$ran msil-via-tir-restored-byref-e2e"
fi
# D163: integer overflow panics in a debug build and wraps in a release build,
# both targets (Java 21, as above).
if run_here "scripts/ci/overflow-profile-e2e.sh"; then
  echo "=== scripts/ci/overflow-profile-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/overflow-profile-e2e.sh dotnet jvm
  ran="$ran overflow-profile-e2e"
fi
# #6263: contract checking follows the build profile (book chapter 17, 17.4).
if run_here "scripts/ci/release-contracts-e2e.sh"; then
  echo "=== scripts/ci/release-contracts-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/release-contracts-e2e.sh dotnet jvm
  ran="$ran release-contracts-e2e"
fi
# #6262: `--shape standalone` runs without a runtime installed, both targets.
if run_here "scripts/ci/standalone-shape-e2e.sh"; then
  echo "=== scripts/ci/standalone-shape-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/standalone-shape-e2e.sh dotnet jvm
  ran="$ran standalone-shape-e2e"
fi
# D167: an array index outside `0 ..< N` panics with the index and length,
# both targets (Java 21, as above).
if run_here "scripts/ci/fixed-array-e2e.sh"; then
  echo "=== scripts/ci/fixed-array-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/fixed-array-e2e.sh dotnet jvm
  ran="$ran fixed-array-e2e"
fi
# #8031: a value reaching an inline range type outside its range panics with
# `RangeViolated`, both targets (Java 21, as above).
if run_here "scripts/ci/range-refinement-e2e.sh"; then
  echo "=== scripts/ci/range-refinement-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/range-refinement-e2e.sh dotnet jvm
  ran="$ran range-refinement-e2e"
fi
# D169, D173: a value-generic record is usable in its own package and from
# another, both targets (Java 21, as above).
if run_here "scripts/ci/value-generic-record-e2e.sh"; then
  echo "=== scripts/ci/value-generic-record-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/value-generic-record-e2e.sh dotnet jvm
  ran="$ran value-generic-record-e2e"
fi
# #9131, D613: a generic of one package that renders its type argument prints the same text for a Char and an Int on every target.
if run_here "scripts/ci/generic-char-e2e.sh"; then
  echo "=== scripts/ci/generic-char-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/generic-char-e2e.sh dotnet jvm
  ran="$ran generic-char-e2e"
fi
# #8179: a sibling package's or a dependency's `inout` receivers, both
# targets (Java 21, as above).
if run_here "scripts/ci/inout-receiver-e2e.sh"; then
  echo "=== scripts/ci/inout-receiver-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/inout-receiver-e2e.sh dotnet jvm
  ran="$ran inout-receiver-e2e"
fi
# #8358, #8337, #8329, #7776: a dependency's (or sibling package's) erased
# receivers, `?` and function values in generics, and branch joins of its
# classes, both targets (Java 21, as above).
if run_here "scripts/ci/restored-dependency-codegen-e2e.sh"; then
  echo "=== scripts/ci/restored-dependency-codegen-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/restored-dependency-codegen-e2e.sh dotnet jvm
  ran="$ran restored-dependency-codegen-e2e"
fi
# docs/70 phase 5c (D1551): the standard library read through the interfaces of the installed
# `Lyric.Stdlib*.dll`, with no stdlib source tree reachable, dotnet.
if run_here "scripts/ci/stdlib-release-layout-e2e.sh"; then
  echo "=== scripts/ci/stdlib-release-layout-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/stdlib-release-layout-e2e.sh
  ran="$ran stdlib-release-layout-e2e"
fi
# D1559: the packed NuGet global tool carries the compiled JVM standard library, and packing without it fails.
if run_here "scripts/ci/tool-pack-e2e.sh"; then
  echo "=== scripts/ci/tool-pack-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/tool-pack-e2e.sh
  ran="$ran tool-pack-e2e"
fi
# #8299: Unit lambdas made in a sibling package's or a dependency's generic,
# both targets (Java 21, as above).
if run_here "scripts/ci/unit-lambda-cross-package-e2e.sh"; then
  echo "=== scripts/ci/unit-lambda-cross-package-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/unit-lambda-cross-package-e2e.sh dotnet jvm
  ran="$ran unit-lambda-cross-package-e2e"
fi
# B0020 (D1460, D1479): packages of one project that import each other, through every command that builds a project.
if run_here "scripts/ci/package-cycle-e2e.sh"; then
  echo "=== scripts/ci/package-cycle-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/package-cycle-e2e.sh dotnet jvm
  ran="$ran package-cycle-e2e"
fi
# #8187: a generic opaque type from a separately built dependency.
if run_here "scripts/ci/generic-opaque-restored-e2e.sh"; then
  echo "=== scripts/ci/generic-opaque-restored-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/generic-opaque-restored-e2e.sh
  ran="$ran generic-opaque-restored-e2e"
fi
if run_here "scripts/ci/dotted-method-collision-e2e.sh"; then
  echo "=== scripts/ci/dotted-method-collision-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/dotted-method-collision-e2e.sh
  ran="$ran dotted-method-collision-e2e"
fi
if run_here "scripts/ci/template-restored-e2e.sh"; then
  echo "=== scripts/ci/template-restored-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/template-restored-e2e.sh
  ran="$ran template-restored-e2e"
fi
if run_here "scripts/ci/reexported-iface-impl-e2e.sh"; then
  echo "=== scripts/ci/reexported-iface-impl-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/reexported-iface-impl-e2e.sh dotnet jvm
  ran="$ran reexported-iface-impl-e2e"
fi
# #9094, #9204, #9077: generics whose types cross a package boundary, dotnet.
if run_here "scripts/ci/cross-package-generics-e2e.sh"; then
  echo "=== scripts/ci/cross-package-generics-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/cross-package-generics-e2e.sh
  ran="$ran cross-package-generics-e2e"
fi
# #7668: a project depending on Lyric.Search builds, runs and tests on both targets.
if run_here "scripts/ci/search-consumer-e2e.sh"; then
  echo "=== scripts/ci/search-consumer-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/search-consumer-e2e.sh
  ran="$ran search-consumer-e2e"
fi
# #7858: `println(x)` writes what `toString(x)` returns for records, lists,
# extern structs and extern objects, on both targets (Java 21, as above).
if run_here "scripts/ci/println-stringify-e2e.sh"; then
  echo "=== scripts/ci/println-stringify-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/println-stringify-e2e.sh
  ran="$ran println-stringify-e2e"
fi
# #8234: a package of several files builds from its files' own parses (a
# header block comment stays a comment; a file of another package is B0013),
# both targets (Java 21, as above).
if run_here "scripts/ci/multi-file-package-merge-e2e.sh"; then
  echo "=== scripts/ci/multi-file-package-merge-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/multi-file-package-merge-e2e.sh dotnet jvm
  ran="$ran multi-file-package-merge-e2e"
fi
# #9069: an enum's representation does not depend on the order `[project.packages]` lists the packages in (D1061),
# and an unqualified `impl` of another package's Lyric interface is a Lyric impl on the JVM (D1062).
if run_here "scripts/ci/enum-package-order-e2e.sh"; then
  echo "=== scripts/ci/enum-package-order-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/enum-package-order-e2e.sh dotnet jvm
  ran="$ran enum-package-order-e2e"
fi
if run_here "scripts/ci/module-val-init-e2e.sh"; then
  echo "=== scripts/ci/module-val-init-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/module-val-init-e2e.sh dotnet jvm native
fi
if run_here "scripts/ci/jvm-imported-iface-impl-e2e.sh"; then
  echo "=== scripts/ci/jvm-imported-iface-impl-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/jvm-imported-iface-impl-e2e.sh
  ran="$ran jvm-imported-iface-impl-e2e"
fi
# docs/70 §9.6, D327: a library build embeds its package interface and
# `lyric interface dump` reads it back, both targets (Java 21, as above).
if run_here "scripts/ci/interface-embed-e2e.sh"; then
  echo "=== scripts/ci/interface-embed-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/interface-embed-e2e.sh dotnet jvm
  ran="$ran interface-embed-e2e"
fi
# docs/70 phase 5b, D1171: the dependency-items census over the staged compiler bundle stays at parity.
# #8279: an indexed callee beside `?` and `await` named from another package
# (a `pub val` list of functions, and a generic function under explicit type
# arguments), both targets (Java 21, as above).
if run_here "scripts/ci/hoisted-callee-cross-package-e2e.sh"; then
  echo "=== scripts/ci/hoisted-callee-cross-package-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/hoisted-callee-cross-package-e2e.sh dotnet jvm
  ran="$ran hoisted-callee-cross-package-e2e"
fi
# D182 (#8339): a single file's features — `--features` with no manifest is
# F0049 from build/run/test/prove, and a file under a manifest that does not
# list it is built and proved with that manifest's features (dotnet + jvm,
# z3 for the proofs; this job has both).
if run_here "scripts/ci/single-file-features-e2e.sh"; then
  echo "=== scripts/ci/single-file-features-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/single-file-features-e2e.sh
  ran="$ran single-file-features-e2e"
fi
# #8321 / #8362: unknown options and surplus positionals are errors, and a
# `--features` name the manifest does not declare is F0050.
if run_here "scripts/ci/cli-args-e2e.sh"; then
  echo "=== scripts/ci/cli-args-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/cli-args-e2e.sh
  ran="$ran cli-args-e2e"
fi
# #8927: public-api-diff walks every per-package interface of a multi-package
# bundle (and Lyric.Stdlib.dll).
if run_here "scripts/ci/public-api-diff-e2e.sh"; then
  echo "=== scripts/ci/public-api-diff-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/public-api-diff-e2e.sh
  ran="$ran public-api-diff-e2e"
fi
# D552 item 4: `[package] stability` parsing and the `lyric publish` refusal
# of `incomplete` packages (F0051, F0052).
if run_here "scripts/ci/publish-stability-e2e.sh"; then
  echo "=== scripts/ci/publish-stability-e2e.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/publish-stability-e2e.sh
  ran="$ran publish-stability-e2e"
fi
# #10617 / D1711: `T?` over BCL members builds, runs and passes ilverify.
if run_here "scripts/ci/nullable-ilverify.sh"; then
  echo "=== scripts/ci/nullable-ilverify.sh ==="
  LYRIC_BIN="$lyric_bin" bash scripts/ci/nullable-ilverify.sh
  ran="$ran nullable-ilverify"
fi
if [[ -z "$ran" ]]; then
  echo "::error::shard ${SHARD_K}/${SHARD_N} selected no files" >&2
  exit 1
fi
echo "Compiler self-tests (shard ${SHARD_K}/${SHARD_N}) ran:$ran" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"


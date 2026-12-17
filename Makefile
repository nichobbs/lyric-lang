# Makefile — convenience targets for the Lyric build/test loops.
#
# These wrap the same commands CI runs (see .github/workflows/ci.yml) and the
# bootstrap script (scripts/bootstrap.sh), with the common gotchas baked in so
# they can't be gotten wrong.  `make` is used (not `just`) because it's
# universally available with no install step.
#
# Two loops matter:
#
#   INNER LOOP (front-end changes: lexer/parser/typechecker/modechecker/fmt)
#     make stage1-fast        # rebuild self-hosted compiler DLLs, skip CLI bundle
#     make self-test NAME=parser
#   The self-test runner compiles a single *_self_test.l against the freshly
#   built stage-1 DLLs in ~seconds — no AOT binary needed.
#
#   WARNING (#6331): `stage1-fast` does NOT rebuild the CLI bundle
#   (Lyric.Lyric.Cli.dll + deps) or ./bin/lyric.  After a `stage1-fast` build,
#   ./bin/lyric still runs the OLD compiler for backend/codegen changes —
#   verify with `make self-test NAME=...`, never with `./bin/lyric` directly,
#   until you've run `make lyric`.  The staged compiler bundle
#   (<libdir>/selfhosted/Lyric.Compiler.dll, which `lyric test` links for
#   compiler-package imports) is stale too: refresh it with
#   `make selfhosted-compiler`.
#
#   END-TO-END LOOP (CLI behaviour, `lyric build/test/...`, ecosystem repros)
#     make lyric              # stage1 + AOT entry-point -> ./bin/lyric symlink
#     ./bin/lyric test --manifest lyric-session/lyric.toml
#
# Since scripts/bootstrap.sh now honours $TMPDIR (it mirrors the F# emitter's
# Path.GetTempPath()), none of these targets need the old `TMPDIR=/tmp` prefix.
#
# ─────────────────────────────────────────────────────────────────────────────
# BOOTSTRAP vs SELF-HOSTED — which compiler am I running?
# ─────────────────────────────────────────────────────────────────────────────
# There are TWO compilers in play.
# See docs/10-bootstrap-progress.md §"Bootstrap stages — which compiler am I running?" for the model.
#
#   1. STAGE 1 (BOOTSTRAP) — the self-hosted compiler sources compiled BY the downloaded
#      Stage 0 seed. Build it with `make lyric`. Use it for day-to-day development.
#
#   2. STAGE 2 (SELF-HOSTED) — the self-hosted compiler compiled BY ITSELF, built
#      as an ISOLATED, self-consistent toolchain by `make stage2`
#      (.bootstrap/stage2/{lib,bin}; no co-mingling with the seed). This is the
#      end-goal and the ship/test toolchain. Run things against it with
#      `make run-stage2 ARGS="..."`.

BUILD_CONFIG ?= Release
# The path names no target framework: Lyric.Cli.Aot.csproj takes its
# framework from the SDK that `bootstrap/global.json` pins and builds into
# bin/<configuration>/, so an SDK bump changes global.json alone.
AOT_BIN := bootstrap/src/Lyric.Cli.Aot/bin/$(BUILD_CONFIG)/lyric

.PHONY: help stage1 stage1-fast aot lyric selfhosted-compiler \
        check-lyric-stale \
        native-rt test-native-rt test-native \
        stage2 stage3 run-stage2 \
        ilverify selfhost-check \
        self-test test-lexer test-parser test-typechecker test-emitter \
        test clean

help: ## Show this help
	@grep -E '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) \
	  | sort \
	  | awk 'BEGIN{FS=":.*## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

# ── Bootstrap stages ────────────────────────────────────────────────────────

# Everything stage 1 compiles from: the self-hosted compiler and stdlib `.l`
# sources, plus the bootstrap script itself.  These are the stamp rule's
# prerequisites so an edited compiler `.l` file makes `make aot` / `make
# lyric` rebuild stage 1 instead of silently embedding stale DLLs (#2706).
#
# NOTE: Stage 0 (F# bootstrap) has been deleted in favor of bootstrap-from-release.
# The bootstrap script downloads the latest self-hosted binary by default and
# uses it as stage-0, eliminating the need to maintain the F# compiler.
STAGE1_SRCS := $(shell find lyric-compiler lyric-stdlib -name '*.l') scripts/bootstrap.sh

stage1: ## Build the full self-hosted compiler + CLI bundle (.bootstrap/stage1)
	@mkdir -p .bootstrap
	@touch .bootstrap/stage1.stamp.start
	./scripts/bootstrap.sh --stage 1
	@# #5611 part 2: stamp with the BUILD-START time (`touch -r`), not "now" at
	@# completion. A `.l` source edited WHILE this build was running has an
	@# mtime after start but before completion; stamping at completion would
	@# make that edit look older than the stamp (falsely "already compiled")
	@# even though this run's `bootstrap.sh` invocation read the file before
	@# the edit landed. Stamping at start means any such edit is correctly
	@# newer than the stamp, so the next `make lyric`/`make aot` rebuilds
	@# instead of silently embedding stale DLLs.
	@touch -r .bootstrap/stage1.stamp.start .bootstrap/stage1.stamp
	@rm -f .bootstrap/stage1.stamp.start

stage1-fast: ## Stage 1 without the CLI bundle -- fastest loop for one package; leaves ./bin/lyric on the OLD compiler (#6331, see WARNING above)
	SKIP_CLI_BUNDLE=1 ./scripts/bootstrap.sh --stage 1
	@echo "WARNING: stage1-fast skipped the CLI bundle -- ./bin/lyric (if built) still runs the OLD compiler,"
	@echo "         and the <libdir>/selfhosted/ compiler bundle"
	@echo "         (Lyric.Compiler.dll, used by 'lyric test' for compiler-package imports) is stale too ('make selfhosted-compiler' refreshes just that)."
	@echo "         Verify with 'make self-test NAME=...'; run 'make lyric' before trusting ./bin/lyric directly."
	@$(MAKE) check-lyric-stale
	# Intentionally NOT touching stage1.stamp here: SKIP_CLI_BUNDLE=1 skips the
	# CLI bundle (which rebuilds the self-hosted compiler DLLs), so the stamp
	# would be stale from the previous full build.  A subsequent `make lyric`
	# must see the stamp as older than any edited .l source so stage1 runs in
	# full (#3583).  Use `make stage1` + `make aot` if you need make lyric too.

# Compares the newest .bootstrap/stage1/*.dll mtime against ./bin/lyric: if a
# stage-1 DLL is newer, some stage-1 rebuild (e.g. `stage1-fast`) has happened
# since ./bin/lyric was last built, and ./bin/lyric may be running stale
# codegen (#6331).  Warning only -- never fails the build.  No-ops when either
# artifact is missing (nothing built yet, or `make clean` was run).
check-lyric-stale: ## Warn if .bootstrap/stage1 DLLs are newer than ./bin/lyric (stale AOT binary, #6331)
	@if [ -d .bootstrap/stage1 ] && [ -x bin/lyric ]; then \
	  newest="$$(ls -t .bootstrap/stage1/*.dll 2>/dev/null | head -n1)"; \
	  if [ -n "$$newest" ] && [ "$$newest" -nt bin/lyric ]; then \
	    echo "WARNING: $$newest is newer than ./bin/lyric -- ./bin/lyric may still be running the OLD compiler."; \
	    echo "         Run 'make lyric' to refresh it, or use 'make self-test NAME=...' for the fast loop instead."; \
	  fi; \
	fi

# `aot` depends on the stage-1 stamp so a direct `make aot` with no prior
# stage 1 builds stage 1 first (via the stamp rule below) instead of failing
# on a missing CLI bundle, and so an out-of-date stamp (a `.l` source newer
# than the last stage-1 build) triggers a rebuild rather than embedding
# stale DLLs.  The stamp is written by `stage1` / `stage1-fast`.
# The recipe keeps --no-incremental on purpose: the AOT trampoline embeds the
# stage-1 DLLs, so a clean C# build is required whenever stage 1 has changed.
aot: .bootstrap/stage1.stamp ## Build the AOT entry-point project (builds stage 1 first when stale)
	cd bootstrap && dotnet build src/Lyric.Cli.Aot --configuration $(BUILD_CONFIG) --no-incremental

.bootstrap/stage1.stamp: $(STAGE1_SRCS)
	$(MAKE) stage1

# `lyric` reaches stage 1 only through `aot` -> stamp (a single serial
# dependency chain), never as a sibling prerequisite — under `make -j` a
# `lyric: stage1 aot` rule would run `stage1` and the stamp rule's recursive
# `$(MAKE) stage1` concurrently, racing on .bootstrap/stage1 (#2706).
lyric: aot ## Build the end-to-end `lyric` binary and symlink it to ./bin/lyric
	@mkdir -p bin
	@ln -sf "../$(AOT_BIN)" bin/lyric
	@echo "lyric binary ready: ./bin/lyric -> $(AOT_BIN)"
	@echo "writing sdk-version.json to .bootstrap/stage1/ (D109 / Q-dist-007) ..."
	@sdk_ver="$$(./bin/lyric --version 2>/dev/null | head -1 | awk '{print $$2}')"; \
	    if [ -z "$$sdk_ver" ]; then \
	        echo "WARNING: could not read version from ./bin/lyric --version; falling back to 0.1.0" >&2; \
	        sdk_ver="0.1.0"; \
	    fi; \
	    printf '{"language_version": "0.1","stdlib_version": "0.1.0","compiler_version": "%s","build_date": "%s"}\n' \
	        "$$sdk_ver" "$$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
	        > .bootstrap/stage1/sdk-version.json
	@echo "deploying the single full Lyric.Stdlib.dll bundle (D111) ..."
	@bash scripts/stage-selfhosted-stdlib.sh ./bin/lyric "$(dir $(AOT_BIN))" .bootstrap/stage1
ifeq ($(SKIP_SELFHOSTED_COMPILER),1)
	@echo "SKIP_SELFHOSTED_COMPILER=1; skipping the self-hosted compiler-DLL staging"
else
	@echo "staging self-hosted compiler DLLs for native lyric test (#3086) ..."
	@bash scripts/stage-selfhosted-compiler.sh ./bin/lyric "$(dir $(AOT_BIN))" .bootstrap/stage1
endif
	# The staging steps above rebuild DLLs into .bootstrap/stage1 AFTER the
	# AOT binary is built, using that very binary — freshen its mtime so
	# `check-lyric-stale` (#6331) doesn't false-positive after every full
	# `make lyric`.
	@touch "$(AOT_BIN)"

# Re-stage only the self-hosted compiler DLLs (after `make lyric
# SKIP_SELFHOSTED_COMPILER=1`, or to refresh them without a full rebuild).
selfhosted-compiler: ## Re-stage the self-hosted compiler bundle (Lyric.Compiler.dll) under <libdir>/selfhosted (#3086)
	@bash scripts/stage-selfhosted-compiler.sh ./bin/lyric "$(dir $(AOT_BIN))" .bootstrap/stage1

# ── Isolated self-hosted ship/test toolchain (stage 2) ──────────────────────
# Stage 2 is the SHIP/TEST toolchain: the stage-1 true compiler rebuilds itself
# and the full stdlib into an isolated, self-consistent root
# (.bootstrap/stage2/{lib,bin}) with NO co-mingling of the seed's artefacts.
# Everything (compiler self-tests, stdlib, ecosystem, user code) should be run
# against THIS toolchain, pinned via `LYRIC_STDLIB_BIN=.bootstrap/stage2/lib`.
# Building it is the runnability gate: a self-hosted emitter bug surfaces here
# as a clean, specific failure rather than as build-system noise.  Requires a
# stage-1 build first (`make stage1` or `make lyric`).
stage2: ## Build the isolated self-hosted ship/test toolchain (.bootstrap/stage2)
	./scripts/bootstrap.sh --stage 2
	@echo "stage-2 toolchain: .bootstrap/stage2/bin/lyric"
	@echo "run things against it with: LYRIC_STDLIB_BIN=$$PWD/.bootstrap/stage2/lib .bootstrap/stage2/bin/lyric ..."

stage3: ## Run the reproducibility-fixpoint diagnostic over stage 2 (non-blocking)
	./scripts/bootstrap.sh --stage 3

# Convenience: run an arbitrary `lyric` invocation against the stage-2 toolchain
# with the stdlib pinned.  Usage: make run-stage2 ARGS="test path/to/foo.l"
run-stage2: ## Run the stage-2 toolchain with stdlib pinned, e.g. ARGS="--version"
	@test -x .bootstrap/stage2/bin/lyric || { echo "no stage-2 toolchain; run 'make stage2' first"; exit 2; }
	LYRIC_STDLIB_BIN="$$PWD/.bootstrap/stage2/lib" .bootstrap/stage2/bin/lyric $(ARGS)

# ── Self-hosted-emitter diagnostics ─────────────────────────────────────────

# Measure self-hosted-EMITTER IL validity: emit the whole compiler closure with
# the self-hosted emitter (the AOT binary routes --target dotnet through
# Msil.Bridge) and run `ilverify` over every emitted DLL.  0 errors is the gate
# for the full self-hosted toolchain (item 2 above) being runnable.  Requires a
# built binary — run `make lyric` first.
ilverify: ## Run the self-hosted-emitter IL-validity gate (scripts/ilverify-selfhosted.sh)
	bash scripts/ilverify-selfhosted.sh "$(AOT_BIN)"

# Classify a single repro: is a misbehaving construct a REAL self-hosted-emitter
# bug, or an environment artifact?  Compiles FILE with the stage-1 toolchain
# — which runs the self-hosted codegen — then runs it and ilverifies
# the emitted DLL, printing a verdict.  Usage: make selfhost-check FILE=repro.l
selfhost-check: ## Classify a repro: real self-hosted bug vs artifact (FILE=repro.l)
	@if [ -z "$(FILE)" ]; then echo "usage: make selfhost-check FILE=path/to/repro.l"; exit 2; fi
	bash scripts/selfhost-check.sh "$(FILE)"

# ── Self-hosted self-tests (fast inner-loop verification) ───────────────────
# Replaces the deleted F# Expecto test projects (`bootstrap/tests/Lyric.*.Tests`,
# #2364): every `*_self_test.l` is a `@test_module` run directly through the
# AOT `./bin/lyric test` binary, which resolves its `Lyric.*` compiler-package
# imports by linking the already-built stage-1 bundle DLLs as restored deps —
# no `LYRIC_LOAD_COMPILER=1` recompile-from-source needed.  Requires a
# previously-built `./bin/lyric` (`make lyric`); it is NOT rebuilt by these
# targets, so pair with `make stage1-fast` for the fast loop.
#
# Usage: make self-test NAME=parser   (runs lyric-compiler/lyric/parser_self_test.l)
# Valid NAMEs include: lexer parser typechecker modechecker contract_elaborator
#                      test_synth manifest fmt cfg contract_meta restored_packages
#                      verifier  (see lyric-compiler/lyric/*_self_test.l for the rest)
#
# Note: On a fresh checkout, running 'make test' or any target that executes
# './bin/lyric' requires building it first; test-emitter now depends on the 'lyric' target.
self-test: check-lyric-stale ## Run one self-hosted self-test, e.g. `make self-test NAME=parser`
	@if [ -z "$(NAME)" ]; then echo "usage: make self-test NAME=parser"; exit 2; fi
	@test -x bin/lyric || { echo "no ./bin/lyric; run 'make lyric' first"; exit 2; }
	./bin/lyric test lyric-compiler/lyric/$(NAME)_self_test.l

test-lexer: ## Run the lexer self-test
	$(MAKE) self-test NAME=lexer

test-parser: ## Run the parser self-test
	$(MAKE) self-test NAME=parser

test-typechecker: ## Run the type-checker self-test
	$(MAKE) self-test NAME=typechecker

# The set of lyric-compiler/lyric/*_self_test.l files empirically verified
# (not just cross-referenced against ci.yml — that approach produced two
# incomplete lists in a row, #5296/#5297) to pass under a plain `./bin/lyric
# test --target dotnet <file>`.  Generated by running every file in the
# directory individually against a from-scratch `make lyric` build and
# keeping the ones that passed; regenerate the same way if this drifts:
#   for t in $$(find lyric-compiler/lyric -name '*_self_test.l' | sort); do
#     ./bin/lyric test --target dotnet "$$t" >/dev/null 2>&1 && echo "$$t"
#   done
# This is deliberately NOT `find lyric-compiler -name '*_self_test.l'`
# unfiltered — of the 118 files in the directory, 12 fail this way:
#   - `--target jvm` only: auto_ffi_jvm_self_test.l, hash_jvm_self_test.l,
#     stdlib_jvm_kernels_self_test.l, self_field_reassign_jvm_self_test.l
#     (the last is JVM-only because bare self-field writes in an `impl`
#     method are silently dropped on MSIL today, #6173).
#     (run via `./bin/lyric test --target jvm <file>` by hand, or see the
#     `compiler-self-tests-jvm` CI job for the full jvm-target list.)
#   - needs `LYRIC_LOAD_COMPILER=1` and/or the native toolchain:
#     llvm_codegen_self_test.l, llvm_collections_self_test.l,
#     llvm_ffi_self_test.l, llvm_heap_self_test.l, llvm_stdlib_self_test.l
#     (see `test-native` below for llvm_ir_self_test.l's sibling).
#     wire_di_self_test.l previously listed here too (blocked on #5021 for
#     `--target dotnet`, docs/44 m-85) — #5021 shipped (D121), so it's back
#     in the list below along with its docs/58 siblings
#     (config_templates_self_test.l, wire_expand_self_test.l,
#     wire_templates_self_test.l).
# Running any of the above through this loop produces a failure unrelated
# to what you're actually testing.
TEST_EMITTER_FILES := \
	lyric-compiler/lyric/alias_impl_self_test.l \
	lyric-compiler/lyric/alias_rewriter_self_test.l \
	lyric-compiler/lyric/app_host_self_test.l \
	lyric-compiler/lyric/aspect_weave_self_test.l \
	lyric-compiler/lyric/async_extern_self_test.l \
	lyric-compiler/lyric/async_generator_self_test.l \
	lyric-compiler/lyric/async_sm_self_test.l \
	lyric-compiler/lyric/async_spawn_self_test.l \
	lyric-compiler/lyric/auto_ffi_self_test.l \
	lyric-compiler/lyric/bitwise_self_test.l \
	lyric-compiler/lyric/block_shadow_self_test.l \
	lyric-compiler/lyric/host_generic_value_self_test.l \
	lyric-compiler/lyric/match_nullary_case_instantiation_self_test.l \
	lyric-compiler/lyric/union_case_named_unit_self_test.l \
	lyric-compiler/lyric/union_shared_case_self_test.l \
	lyric-compiler/lyric/list_tuple_elem_methods_self_test.l \
	lyric-compiler/lyric/bounded_generic_ops_self_test.l \
	lyric-compiler/lyric/generic_default_named_self_test.l \
	lyric-compiler/lyric/open_alias_self_test.l \
	lyric-compiler/lyric/generic_overload_arity_self_test.l \
	lyric-compiler/lyric/explicit_type_args_checked_self_test.l \
	lyric-compiler/lyric/interface_method_generic_self_test.l \
	lyric-compiler/lyric/generic_interface_self_test.l \
	lyric-compiler/lyric/self_join_self_test.l \
	lyric-compiler/lyric/method_generic_self_test.l \
	lyric-compiler/lyric/open_receiver_self_test.l \
	lyric-compiler/lyric/generic_member_stdlib_native_self_test.l \
	lyric-compiler/lyric/byte_arithmetic_self_test.l \
	lyric-compiler/lyric/string_concat_operand_self_test.l \
	lyric-compiler/lyric/cfg_self_test.l \
	lyric-compiler/lyric/cfg_single_file_self_test.l \
	lyric-compiler/lyric/class_encoding_self_test.l \
	lyric-compiler/lyric/cli_build_self_test.l \
	lyric-compiler/lyric/cli_layers_self_test.l \
	lyric-compiler/lyric/cli_restore_self_test.l \
	lyric-compiler/lyric/cli_npm_shims_self_test.l \
	lyric-compiler/lyric/cli_shared_self_test.l \
	lyric-compiler/lyric/cli_suggest_self_test.l \
	lyric-compiler/lyric/cli_upgrade_self_test.l \
	lyric-compiler/lyric/cli_version_self_test.l \
	lyric-compiler/lyric/cli_workspace_builder_self_test.l \
	lyric-compiler/lyric/closure_correctness_self_test.l \
	lyric-compiler/lyric/closure_zero_overhead_self_test.l \
	lyric-compiler/lyric/compiler_bugs_3502_3505_3547_self_test.l \
	lyric-compiler/lyric/config_closure_self_test.l \
	lyric-compiler/lyric/config_templates_self_test.l \
	lyric-compiler/lyric/const_pattern_self_test.l \
	lyric-compiler/lyric/contract_elaborator_self_test.l \
	lyric-compiler/lyric/contract_meta_emit_self_test.l \
	lyric-compiler/lyric/contract_meta_self_test.l \
	lyric-compiler/lyric/conv_methods_self_test.l \
	lyric-compiler/lyric/coverage_self_test.l \
	lyric-compiler/lyric/cross_package_generics_self_test.l \
	lyric-compiler/lyric/datetime_tostring_self_test.l \
	lyric-compiler/lyric/defer_self_test.l \
	lyric-compiler/lyric/derives_self_test.l \
	lyric-compiler/lyric/emitter_project_self_test.l \
	lyric-compiler/lyric/enum_case_collision_self_test.l \
	lyric-compiler/lyric/enum_closure_pattern_bind_self_test.l \
	lyric-compiler/lyric/ensures_self_test.l \
	lyric-compiler/lyric/enum_msil_self_test.l \
	lyric-compiler/lyric/equality_self_test.l \
	lyric-compiler/lyric/extern_enum_flags_self_test.l \
	lyric-compiler/lyric/extern_iter_self_test.l \
	lyric-compiler/lyric/extern_option_self_test.l \
	lyric-compiler/lyric/ffi_iface_impl_self_test.l \
	lyric-compiler/lyric/float32_self_test.l \
	lyric-compiler/lyric/fmt_self_test.l \
	lyric-compiler/lyric/for_loop_dispose_extern_self_test.l \
	lyric-compiler/lyric/for_loop_slice_self_test.l \
	lyric-compiler/lyric/func_default_args_self_test.l \
	lyric-compiler/lyric/generator/generator_self_test.l \
	lyric-compiler/lyric/generic_extern_self_test.l \
	lyric-compiler/lyric/generic_slice_self_test.l \
	lyric-compiler/lyric/generic_specialization_self_test.l \
	lyric-compiler/lyric/hof_type_propagation_self_test.l \
	lyric-compiler/lyric/impl_method_self_test.l \
	lyric-compiler/lyric/implicit_self_msil_self_test.l \
	lyric-compiler/lyric/import_extern_self_test.l \
	lyric-compiler/lyric/inbundle_generics_self_test.l \
	lyric-compiler/lyric/init_self_test.l \
	lyric-compiler/lyric/inout_field_self_reassign_self_test.l \
	lyric-compiler/lyric/jimage_self_test.l \
	lyric-compiler/lyric/jvm_auto_ffi_bridge_self_test.l \
	lyric-compiler/lyric/jvm_impl_extern_class_self_test.l \
	lyric-compiler/lyric/jvm_sourcefile_attr_self_test.l \
	lyric-compiler/lyric/jvm_trycatch_bridge_self_test.l \
	lyric-compiler/lyric/layers_self_test.l \
	lyric-compiler/lyric/lexer_self_test.l \
	lyric-compiler/lyric/list_value_compare_self_test.l \
	lyric-compiler/lyric/llvm_ir_self_test.l \
	lyric-compiler/lyric/llvm_tir_self_test.l \
	lyric-compiler/lyric/loop_eh_collection_self_test.l \
	lyric-compiler/lyric/loop_invariant_self_test.l \
	lyric-compiler/lyric/manifest_self_test.l \
	lyric-compiler/lyric/map_enhancements_self_test.l \
	lyric-compiler/lyric/map_key_self_test.l \
	lyric-compiler/lyric/map_option_self_test.l \
	lyric-compiler/lyric/map_value_self_test.l \
	lyric-compiler/lyric/match_arm_return_ensures_self_test.l \
	lyric-compiler/lyric/match_compound_self_test.l \
	lyric-compiler/lyric/method_contracts_self_test.l \
	lyric-compiler/lyric/invariant_self_test.l \
	lyric-compiler/lyric/name_resolution_self_test.l \
	lyric-compiler/lyric/nan_compare_self_test.l \
	lyric-compiler/lyric/module_val_collections_self_test.l \
	lyric-compiler/lyric/imported_union_case_ctor_self_test.l \
	lyric-compiler/lyric/modechecker_self_test.l \
	lyric-compiler/lyric/module_val_self_test.l \
	lyric-compiler/lyric/mono_self_test.l \
	lyric-compiler/lyric/mono_shadow_self_test.l \
	lyric-compiler/lyric/msil_codegen_diag_self_test.l \
	lyric-compiler/lyric/msil_project_bridge_self_test.l \
	lyric-compiler/lyric/multi_impl_iface_result_self_test.l \
	lyric-compiler/lyric/named_arg_order_self_test.l \
	lyric-compiler/lyric/nested_constructor_pattern_self_test.l \
	lyric-compiler/lyric/nested_generic_self_test.l \
	lyric-compiler/lyric/nested_slice_for_jvm_self_test.l \
	lyric-compiler/lyric/option_match_self_test.l \
	lyric-compiler/lyric/overflow_panic_self_test.l \
	lyric-compiler/lyric/fixed_array_self_test.l \
	lyric-compiler/lyric/fixed_array_panic_self_test.l \
	lyric-compiler/lyric/overflow_self_test.l \
	lyric-compiler/lyric/record_eq_self_test.l \
	lyric-compiler/lyric/byvalue_record_self_test.l \
	lyric-compiler/lyric/inline_union_self_test.l \
	lyric-compiler/lyric/record_omitted_default_self_test.l \
	lyric-compiler/lyric/outparam_self_test.l \
	lyric-compiler/lyric/package_merge_self_test.l \
	lyric-compiler/lyric/parser_self_test.l \
	lyric-compiler/lyric/pattern_lowering_self_test.l \
	lyric-compiler/lyric/pconstructor_typed_binding_self_test.l \
	lyric-compiler/lyric/plugin_codec_self_test.l \
	lyric-compiler/lyric/plugin_expand_self_test.l \
	lyric-compiler/lyric/plugin_manifest_self_test.l \
	lyric-compiler/lyric/plugin_sdk_self_test.l \
	lyric-compiler/lyric/projectable_self_test.l \
	lyric-compiler/lyric/propagate_self_test.l \
	lyric-compiler/lyric/qualified_union_case_self_test.l \
	lyric-compiler/lyric/quantifier_ident_self_test.l \
	lyric-compiler/lyric/range_subtype_self_test.l \
	lyric-compiler/lyric/record_field_closure_self_test.l \
	lyric-compiler/lyric/record_arith_self_test.l \
	lyric-compiler/lyric/record_option_field_self_test.l \
	lyric-compiler/lyric/record_semantics_self_test.l \
	lyric-compiler/lyric/release_self_test.l \
	lyric-compiler/lyric/restored_packages_self_test.l \
	lyric-compiler/lyric/result_ensures_accessor_self_test.l \
	lyric-compiler/lyric/result_generic_specialization_self_test.l \
	lyric-compiler/lyric/return_in_try_self_test.l \
	lyric-compiler/lyric/process_stdin_self_test.l \
	lyric-compiler/lyric/secure_random_self_test.l \
	lyric-compiler/lyric/self_method_call_self_test.l \
	lyric-compiler/lyric/slice_append_widening_self_test.l \
	lyric-compiler/lyric/slice_array_abi_self_test.l \
	lyric-compiler/lyric/slice_literal_binding_array_self_test.l \
	lyric-compiler/lyric/slice_fastpath_listbacked_dotnet_self_test.l \
	lyric-compiler/lyric/slice_fastpath_self_test.l \
	lyric-compiler/lyric/slice_ops_self_test.l \
	lyric-compiler/lyric/slice_string_self_test.l \
	lyric-compiler/lyric/sort_self_test.l \
	lyric-compiler/lyric/source_path_diagnostics_self_test.l \
	lyric-compiler/lyric/generic_interface_native_gate_self_test.l \
	lyric-compiler/lyric/generic_interface_restored_self_test.l \
	lyric-compiler/lyric/default_method_cross_package_self_test.l \
	lyric-compiler/lyric/default_arg_cross_package_self_test.l \
	lyric-compiler/lyric/stdlib_generic_iface_self_test.l \
	lyric-compiler/lyric/stdlib_builders_self_test.l \
	lyric-compiler/lyric/stdlib_generic_mono_self_test.l \
	lyric-compiler/lyric/string_bounds_self_test.l \
	lyric-compiler/lyric/string_builder_self_test.l \
	lyric-compiler/lyric/string_case_locale_self_test.l \
	lyric-compiler/lyric/string_ordinal_self_test.l \
	lyric-compiler/lyric/stubbable_self_test.l \
	lyric-compiler/lyric/synthesized_method_self_test.l \
	lyric-compiler/lyric/task_kernel_record_self_test.l \
	lyric-compiler/lyric/task_shadow_self_test.l \
	lyric-compiler/lyric/test_synth_self_test.l \
	lyric-compiler/lyric/toarray_array_abi_self_test.l \
	lyric-compiler/lyric/try_catch_expr_self_test.l \
	lyric-compiler/lyric/tuple_none_typearg_self_test.l \
	lyric-compiler/lyric/tuple_nullary_case_self_test.l \
	lyric-compiler/lyric/tuple_inbundle_generic_self_test.l \
	lyric-compiler/lyric/typechecker_extern_dedup_self_test.l \
	lyric-compiler/lyric/typechecker_self_test.l \
	lyric-compiler/lyric/typed_ffi_delegate_self_test.l \
	lyric-compiler/lyric/uniform_abi_valuetype_self_test.l \
	lyric-compiler/lyric/union_case_collision_self_test.l \
	lyric-compiler/lyric/union_ctor_return_context_self_test.l \
	lyric-compiler/lyric/union_list_match_self_test.l \
	lyric-compiler/lyric/verifier_records_self_test.l \
	lyric-compiler/lyric/verifier_self_test.l \
	lyric-compiler/lyric/weaver_self_test.l \
	lyric-compiler/lyric/wide_local_slot_self_test.l \
	lyric-compiler/lyric/wire_di_self_test.l \
	lyric-compiler/lyric/wire_expand_self_test.l \
	lyric-compiler/lyric/wire_templates_self_test.l \
	lyric-compiler/lyric/yaml_stdlib_field_abi_self_test.l

test-emitter: lyric ## Run the empirically-verified --target dotnet, no-special-env self-test set (see the list comment above for exclusions)
	@status=0; \
	for t in $(TEST_EMITTER_FILES); do \
	  echo "=== $$t ==="; \
	  ./bin/lyric test --target dotnet "$$t" || status=1; \
	done; \
	exit $$status

test: test-emitter ## Run every self-hosted compiler self-test (dotnet target; see test-emitter's header comment for what's intentionally excluded, and test-native for the LLVM backend)

# ── Native backend (LLVM) ───────────────────────────────────────────────────
# The Lyric.Llvm* packages build into stage 1 automatically
# (Lyric.Emitter imports Lyric.LlvmBridge, so they are in the Lyric.Cli
# closure); these
# targets cover the C runtime and the backend self-tests.

native-rt: ## Build the native runtime static library (lyric-rt/build/lyric_rt.a)
	$(MAKE) -C lyric-rt

test-native-rt: ## Run the lyric-rt C unit tests
	$(MAKE) -C lyric-rt test

test-native: native-rt ## Run the native backend self-tests (needs clang and ./bin/lyric)
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_ir_self_test.l
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_tir_self_test.l
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_codegen_self_test.l
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_byvalue_record_self_test.l
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_inline_union_self_test.l
	LYRIC_LOAD_COMPILER=1 ./bin/lyric test lyric-compiler/lyric/llvm_invariant_boundary_self_test.l

# ── Maven resolver ──────────────────────────────────────────────────────────

# Skips the rebuild once resolver/target/lyric-resolver.jar exists, with no
# check against resolver/pom.xml or resolver/src mtimes -- a local checkout
# that edits the resolver and re-runs this without `rm -rf resolver/target`
# first keeps using the stale jar. Safe in CI: actions/checkout's default
# `clean: true` wipes resolver/target/ at the start of every run.
maven-resolver: ## Build resolver/pom.xml into resolver/target/lyric-resolver.jar
	@[ -f resolver/target/lyric-resolver.jar ] && echo "lyric-resolver.jar already built: resolver/target/lyric-resolver.jar" || \
	  ( bash scripts/ci/build-maven-resolver.sh && echo "lyric-resolver.jar built: resolver/target/lyric-resolver.jar" )

# ── Housekeeping ────────────────────────────────────────────────────────────

clean: ## Remove bootstrap artefacts (.bootstrap) and the ./bin symlink
	rm -rf .bootstrap bin

# CLAUDE.md

Guidance for Claude Code (and future agents) working in this repository.

## What this repository is

Lyric is a safety-oriented application language targeting .NET. The self-hosted
compiler is written in Lyric and lives in `lyric-compiler/lyric/`. The repository contains:

- `README.md` — entry point. Lists the documentation map and reading order.
- `docs/00-overview.md` — design philosophy, target audience.
- `docs/01-language-reference.md` — authoritative language description (v0.1).
- `docs/02-worked-examples.md` — non-trivial programs in proposed-Lyric.
- `docs/decisions/` — the decision log, one file per entry (new decisions go here; see `docs/decisions/README.md`). `docs/03-decision-log.md` is the frozen historical archive of entries up to `D-progress-885` plus legacy `DNNN`/`D-N-NNN`; ids cross-reference across both.
- `docs/04-out-of-scope.md` — what we deliberately don't do.
- `docs/05-implementation-plan.md` — phased plan from v0.1 to self-hosting.
- `docs/06-open-questions.md` — unresolved design questions for Phase 0.
- `docs/07-references.md` — external standards and prior art.
- `docs/grammar.ebnf` — formal grammar (Phase 0 deliverable #4).
- `docs/08-contract-semantics.md` — operational semantics for contracts (Phase 0 deliverable #5).
- `docs/09-msil-emission.md` — MSIL emission strategy (Phase 0 deliverable #7).
- `docs/10-bootstrap-progress.md` — shipped-milestone status against the phased plan. Its log section is a frozen archive; new progress entries go in `docs/progress/`, one file per entry (see `docs/progress/README.md`).
- `docs/10-stdlib-plan.md` — standard library module design and stability cut plan.
- `docs/11-stdlib-examples.md` — worked examples that exercise the standard library.
- `docs/12-todo-plan.md` — running task list for in-flight and upcoming work.
- `docs/13-tutorial.md` — narrative tutorial walking from hello-world to contracts.
- `docs/14-native-stdlib-plan.md` — `lyric-stdlib/std/_kernel/` extern-boundary design.
- `docs/15-phase-4-proof-plan.md` — Phase 4 verifier design (VC IR, SMT bridge).
- `docs/16-lsp-vscode-plan.md` — LSP server and VS Code extension plan.
- `docs/17-axiom-audit.md` — audit checklist for `@axiom` declarations.
- `docs/18-jvm-emission.md` — JVM bytecode emission strategy (Phase 6; self-hosted Lyric emitter shipped in `lyric-compiler/jvm/`).
- `docs/19-multi-file-packages.md` — multi-file package linking design.
- `docs/20-project-as-dll.md` — `lyric.toml`-driven multi-package build and DLL bundling.
- `docs/21-nuget-linking.md` — NuGet dependency resolution and `[nuget]` table design.
- `docs/22-distribution-and-tooling.md` — CLI distribution, install, and update design.
- `docs/23-fsharp-shim-elimination.md` — plan for removing F#-side shims as the self-hosted compiler matures.
- `docs/24-build-features.md` — `--features` / `[features]` conditional-compilation design.
- `docs/24-test-runner-plan.md` — `lyric test` design (single-file v1, multi-file v2).
- `docs/25-config-blocks.md` — `config { }` block design for compile-time DI configuration.
- `docs/26-aspects.md` — aspect-oriented cross-cutting concern design.

### Exploratory sketches (numbered ≥ 27)

These are pressure-test docs that surface design tensions before any
implementation. Each sketch builds on a base spec doc and is cited
from that doc's open-questions section. A sketch starts unbacked and
becomes the source-of-truth design for its slice once a decision-log
entry codifies its tensions; the sketch's status header carries the
backing entry's id.

- `docs/27-aspect-libraries.md` — cross-package aspect distribution design (extends D047). _Specced in D050._
- `docs/28-std-aspects-sketch.md` — `Std.Aspects` worked-example pressure-test for D047 + 27. _Drafted (worked example, not spec)._
- `docs/29-config-v2-sketch.md` — file-based source + layered precedence v2 sketch (extends D046). _Specced in D048._
- `docs/30-aspect-contract-inheritance-sketch.md` — aspect-to-aspect contract inheritance v1.x sketch (extends D047, addresses Q-aspects-006). _Specced in D049._
- `docs/31-maven-linking.md` — Maven Central dependency resolution and `[maven]` table design (JVM target). _Specced in D053._
- `docs/32-junit-runner-sketch.md` — JUnit 5 `TestEngine` adapter for `lyric test --target jvm` (extends Q-J007 from `docs/18-jvm-emission.md`). _Partially implemented in D-progress-206 (B126): `@LyricTest` annotation class + `Jvm.TestEngine` shipped; full `LyricTestEngine` deferred to B127+._
- `docs/33-platform-parity-remediation.md` — platform-parity remediation plan (docs audit, JVM/MSIL self-hosted pipeline R1–R6). _Backed by D058 (MSIL PE emitter) and D-progress-227–239._
- `docs/34-distribution-strategy.md` — compiler and stdlib distribution channels (NuGet global tool, standalone ZIP, future AOT binary, bootstrap pipeline). _Specced in D059._
- `docs/35-js-wasm-component-sketch.md` — WebAssembly target and JS ecosystem integration, rewritten 2026-10 around the native (LLVM) backend retargeted to `wasm32` (the earlier .NET `wasi-wasm` premise is dropped): two output shapes from one code generator (`module` = core wasm + JS glue for browser UI/WebGPU, `component` = WASI Component + WIT for jco/wasmtime), wasi-sdk toolchain and per-triple `lyric_rt`, single-threaded v1 profile, a wasm32 audit of the native backend (ARC header layout, 64-bit size tables, `llvm.coro.size.i64`, pointer-as-`Long` kernel externs, host-only link step), WIT type mapping and canonical-ABI wrappers, `[wasm]`/`[npm]` manifest tables, NPM extern shims, degraded-semantics policy, and phases W0-W5 (W1 = 32-bit `Float`, owned by the docs/67 G1 work stream). _Specced in D-progress-1028 and implemented through W5 (D-progress-1029 to 1038: module and component shapes, `[wasm]`, `[npm]` restore, NPM imports, `B0060`-`B0063`); remaining work in #8117 and #8118; Q-JS-001/003/004/005/006 resolved (006 in D184, the async ABI design), Q-JS-002/007-009 open. The book covers it in chapter 32._
- `docs/35-lambda-library.md` — `lyric-lambda`, `lyric-aws-secrets`, and `lyric-aws-xray` design (the libraries now live in `nichobbs/lyric-ecosystem` as `Lyric.Lambda`, `Lyric.AwsSecrets`, `Lyric.AwsXRay`, D620): SQS, SNS, S3, EventBridge, DynamoDB, Kinesis event handlers; TOKEN/REQUEST/HTTP API authorizers; `@secretsManager`/`@parameterStore` config-block annotations; AOT-safe handler registration (`Lambda.Direct`); JVM target (`feature = "jvm"`); AWS X-Ray active tracing aspect (`AwsXRay.Tracing`). _Specced in D062, D063, D064. The API Gateway/ALB router bridge and `Lambda.Stream` response streaming were withdrawn under D552 (never implemented); `lyric-aws-secrets` dropped `SecretsError.NotImplemented` and its native annotation path._
- `docs/36-v1-roadmap.md` — v1.0 release roadmap: gate decisions, six critical-path milestones (Q011 surface freeze, CST formatter sunset, JVM channel resolution, M5.3 stage-6 finish, Q022/Q021 language gaps, distribution/signing), and bootstrap-grade gaps with explicit workarounds.
- `docs/37-grpc-proto-sketch.md` — gRPC and Protobuf binding design: Lyric ↔ proto type mapping, `Result[T,E]` → gRPC Status, enum-with-payload → `oneof`, hybrid field-numbering (declaration-order default + lock file + `@proto_field` override), async streaming model (forward-looking, M1.4+), `lyric-grpc` library structure, `RequiresGrpcAuth` and `GrpcCircuitBreaker` aspect templates, tooling (`lyric grpc spec`, `lyric generate grpc`). _Unbacked (Q-G-001–Q-G-007 open)._
- `docs/38-workspace.md` — workspace (root `[workspace]` table, auto-discovery, member opt-out), git dependency form (`git`, `tag`/`rev`/`branch`, `subdir`), workspace overrides, transitive native dep propagation, and an exploratory sketch of eliminating `[nuget]`/`[maven]` from application manifests. _Specced in D073. Open questions Q-W-001–Q-W-004._
- `docs/39-package-registry.md` — Lyric package registry design: NuGet.org as the .NET channel, GitHub Packages Maven as the JVM channel, `lyric publish` and `lyric restore` flows, package naming convention, `lyric search` via NuGet tag filter, lock-file checksums, private feeds, and first-party ecosystem publish order. _Specced in D074. Open questions Q-R-001–Q-R-004._
- `docs/40-source-generators.md` — custom source generator API: `@generate` unified annotation form (replaces `@derive`), built-in vs custom generator resolution, `Lyric.GeneratorSdk` types, generators as `@plugin` records implementing the `SourceGenerator` plugin point (protocol 3.0, docs/69) with a `ProjectRead` capability, security and trust, phasing, and open questions (Q-SG-001/003 resolved in D207). _Specced in D075; plugin form in D207._
- `docs/41-self-hosted-compiler-gap-analysis.md` — static audit (2026-05-20) of the self-hosted compiler vs. the language reference. Documents the pipeline disconnect (self-hosted backends bypass middle-end), per-feature MSIL and JVM coverage, F#-only constructs, and a seven-band remediation plan toward a production-ready self-hosted compiler on both targets. _Unbacked — see §9 bands for planned remediation._
- `docs/42-extern-metadata-resolution.md` — metadata-based extern signature resolution design (epic #1622, Band 4 of #1470): replaces the hardcoded `clrAssemblyForType` table + the auto-FFI `(object…) : void` guess with a **pure-Lyric CLI-metadata reader** that parses reference-assembly bytes directly (inverting the emitter's `pe.l`/`tables.l`/`heaps.l` writer). Resolves the D-progress-268 `Type.GetType`-null blocker (pure byte reading, no runtime type loading), rejects `System.Reflection.Metadata` (struct-FFI-hostile) and `MetadataLoadContext` (NuGet-only/AOT-risk), and lays out a five-phase plan. _Unbacked — see §5 for the phased plan; open questions Q-MD-001–Q-MD-005._
- `docs/43-in-bundle-generics-plan.md` — execution plan for emitting *truly generic* in-bundle types (GenericParam table 0x2A + VAR fields + instantiated TypeSpec construction/field/match) in the self-hosted MSIL backend, so generic records/unions and the stdlib `Option`/`Result` byte-match the F# emitter. The prerequisite for full Stage 3 (#2362) byte-match within epic #2359 (Stages 1/2/4 merged; Stage 5 #2364 pending). Recommends an `MGenericInstByName`/`MNewobjGenericByName` by-name encoding (TypeDef resolved at lowering), documents the validated GenericParam wire format vs `Lyric.Stdlib.dll`, and sequences Box[T] → Maybe[T] → stdlib stage-3 byte-match. _Implemented for in-bundle types (D-progress-453 records, D-progress-455 unions): in-bundle generic **records and unions** ship (GenericParam table 0x2A + VAR fields + arity-suffixed names + TypeSpec construction/field-read; union cases extend the open base instantiation `Maybe`1<!0>`, nullary cases are `newobj`-each-time with no singleton), verified by `inbundle_generics_self_test.l` (16 cases). #2362 is closed: the exact stage-3 stdlib byte-match was **not pursued** — the self-hosted emitter already produces structurally-correct generic `Option`/`Result` but carries the arity-suffix correctness fix F# omits, and self-compiling the whole stdlib is blocked on self-hosted front-end completeness (docs/41 §R7). Plan corrections: the `` `<arity> `` name suffix is required for multi-field value-type layout, and a generic type's ctor must `stfld` through the open self-TypeSpec. **Q-GEN-001 resolved** (F# emits no singleton for `Option_None`; nullary generic cases are constructed via `newobj`). Open questions Q-GEN-002–Q-GEN-005 (linked from docs/41 Band 4)._
- `docs/44-jvm-production-readiness-plan.md` — JVM production-readiness audit and remediation plan: the JVM counterpart to docs/41 (which excludes JVM) and docs/33 (narrow 20-program parity). Audits the self-hosted JVM backend code-as-source-of-truth (validated by building/running real programs on JDK 21), catalogues BLOCKER/MAJOR/MINOR findings (closures panic, async/`?` synchronous stubs, aspects not woven, `Float`→`double` and complex-assignment silent miscompiles, generics erased, `_kernel_jvm` never loaded by the self-hosted source loader, Maven self-hosting absent + orphaned `resolver/`, F#-host `Lyric.Jvm.Hosts` debt, CLI emits `.dll`+`runtimeconfig.json` for JVM), and sequences remediation into bands J0–J7. Documents the two JVM code paths (emission library vs user compile pipeline); J0 items are done and the JVM umbrella epic is #2663 (sub-tasks #2664–#2670). _Unbacked — needs a decision-log entry codifying band order and the G1 channel decision._
- `docs/45-contract-metadata-direct-resolution.md` — contract metadata distribution design for restored Lyric packages: migrates from current synthesis → parse → recheck per consumer to metadata-direct symbol table construction (mirroring auto-FFI for external types). Adds explicit `visibility` field and dependency manifest to metadata; validates once at library build. Breaks v2 support immediately (format version 3). Eliminates per-consumer overhead, simplifies preamble logic, strengthens visibility guarantees. _Specced in D098. Phase 1 (`Lyric.ContractMetaEmit` v3 emitter) shipped in D-progress-471. Phases 2–5 deferred pending #2580._
- `docs/46-const-patterns.md` — const patterns in match arms: `@Ident` syntax to reference compile-time `val` constants instead of raw literals, disambiguated from variable bindings, zero runtime overhead via type-check-time constant resolution. _Shipped in D-progress-523. Q-MP-001 resolved._
- `docs/47-import-extern-syntax.md` — `import extern` syntax for external types: unify Lyric package imports and external-type imports under one mechanism, with aliasing at the import site. Reduces boilerplate and makes the FFI boundary clearer. _Specced in D116 (Q47-001–Q47-004 resolved); Phase 1 parser support in PR #3728; Phase 2 type-checker integration deferred._
- `docs/48-constructor-shorthand.md` — Constructor shorthand for extern types: enable `.new(args)` calls on external types, eliminating `@externTarget` wrapper functions and aligning MSIL with JVM behavior. _Specced in D117 (Q48-003 resolved); Q48-001 (generic constructors) and Q48-002 (async constructors) deferred to follow-up._
- `docs/49-methods-in-types.md` — Methods inside type definitions: design space that led to D037. Documents how methods in type bodies desugar to UFCS-style functions, with explicit receiver (`self: in Type`) and zero new semantic surface area. Pressure-test record of design tensions (principle vs. pragmatism, parser simplicity, compatibility) that influenced the shipped design. _Specced in D037 (accepted 2026-04-30)._
- `docs/50-ffi-delegates-proposal.md` — Proposal to pass Lyric lambdas/method references to .NET methods expecting strongly-typed delegates via auto-FFI: once lambdas are strongly typed (Epic #1877), a Lyric `TFunction` signature structurally matches a .NET delegate's `.Invoke` signature, so FFI bridging collapses to a direct `ldftn`/`newobj` delegate instantiation with no adapter-thunk synthesis. Depends on `docs/52`/`docs/53`. _Specced in D122: shipped bounded to `@externTarget` functions' own `TFunction`-typed parameters (not the general "every lambda gets a nominally-typed delegate" ABI this doc originally proposed — that would need to touch `typeExprToMsilCtx`'s shared default, too much blast radius). Verified against a real BCL API with a value-type delegate argument (`SocketsHttpHandler.ConnectCallback`). `UnixSocketHttpClient.cs` migrated to pure Lyric in D-progress-686 (`Std.HttpHost`), the last CLI-host-assembly dependency in the HTTP stack — closed three latent `emitGenericExternMember` bugs constructing/returning a value-type generic extern (`ValueTask`1`); see D-progress-686 for the scope boundary (instance-method calls on a value-type generic receiver are called on its address with `call`, D1465)._
- `docs/51-ffi-interfaces-proposal.md` — Implementing external .NET interfaces from Lyric: an `impl <ExternInterface> for Record { … }` block emits an `InterfaceImpl` row against the existing TypeRef, with the CLR FQN resolved through the `import extern` / `extern type` table. _Specced in D105. Phases 1 (non-generic emission), 2 (metadata-based signature validation, `F0021`–`F0023`, `F0034`), and 3 (widening to extern-interface-typed bindings / parameters) shipped; closed generic external interfaces (`IEquatable<T>`, `IComparable<T>`, `IEnumerable<T>`-shaped) ship via TypeSpec emission + CLR name-matching through the TypeSpec; structural validation substitutes `STVar` against the iface's resolved type args and lifts F0024 for `STSzArray` / `STByRef` / `STNamedGenericInst` shapes, leaving `F0024` narrowed to (never actually removed from) its one remaining job: `validateOneExternImplMsil`'s iface-FQN-typo guard, live and firing continuously since before #6547 — an earlier review pass on #6547 mistook the panic→diagnostic conversion (#4898) for a brand-new use of the code; see `docs/51`'s own "F0024" section for the correction. (`F0020` is unrelated to this family — it is `propagate.l`'s pre-existing "`?` in a non-`Result`/`Option` function" check; the FFI "not an interface" diagnostic that once collided with it was renumbered to `F0034` by #6648.)  `STMVar` (method-generic iface methods) and exotic shapes (`STPtr`, `STFnPtr`, `STArray` rank > 1) silent-skip per-method F0022/F0023 validation; F0021 still fires for any missing impl methods on the iface. Bridge-thunk synthesis is confirmed N/A for the current Lyric MSIL ABI; LSP "Implement Interface" scaffolding shipped in #3861. Remaining-work implementation plans live in docs/51 §"Remaining work" with concrete file/line references._
- `docs/52-strongly-typed-lambdas-proposal.md` — Proposal to replace the interim uniform `Func<object, ..., object>` lambda ABI with a strongly-typed MSIL lambda ABI: eliminates primitive boxing/unboxing on captures and call args, lets the JIT inline/optimize lambda bodies, and removes FFI adapter-thunk friction against nominal .NET delegates. _Shipped as Epic #1877 Phase 2 (D113 — closure class synthesis for zero-overhead lambda captures; see `docs/53` for the concrete implementation plan)._
- `docs/53-epic-1877-implementation-plan.md` — Concrete implementation plan for `docs/52`'s strongly-typed lambda ABI (Option 2A: synthesize custom MSIL `.class` closure-environment types instead of `object[]` arrays). _Shipped (D113); verified by `closure_zero_overhead_self_test.l` (16 cases, MSIL + JVM parity)._
- `docs/54-docker-client-library-sketch.md` — Design for `lyric-docker`, a type-safe Docker daemon API client over Unix sockets (Linux/macOS) / named pipes (Windows), with OpenAPI-generated bindings and `Result[T, Error]`-returning async operations. _Phase 1 shipped (D-progress-541); Phase 2 planned._
- `docs/55-bmode-aspect-libraries-plan.md` — implementation plan for cross-package library aspect distribution's B-mode half (extends docs/27 §6.1, Q-aspectlib-001/-009). B-mode was speced (D047-revision 2026-05-08) but, until this shipped, only C-mode (`@inline_template`) existed — reified generic *methods* (MVAR), the originally-envisioned B-mode artifact, aren't buildable (only generic *types* are reified; docs/43 Q-GEN-002). Ships **B′-mode**: a monomorphisation-based variant implemented as a weaver-native shape cache (not `Lyric.Mono` — an aspect body is never itself generic-typed AST, so Mono's `TVar`-substitution engine doesn't apply), getting B-mode's zero-boxing/type-safety/dedup properties without the MVAR prerequisite (but not the "callable from non-Lyric consumers" property, which only true reified generics would provide). _Specced and implemented in D114 (contract-metadata `bmode` discriminator, weaver `CollectedTemplate` ground truth + A0046 diagnostic, shape-keyed specialisation, no new MSIL/JVM codegen needed). `docs/56`'s row-typed `args` is the next follow-on extension of this path._
- `docs/56-row-typed-aspect-args-sketch.md` — pressure-test sketch for row-polymorphic (`where TArgs has {field: Type}`) named-field access on B′-mode aspect `args`, extending docs/55. Scopes the constraint-satisfaction check to compiler-synthesized `TArgs` only (never user-nameable), keeping it a bounded per-specialisation-site structural check rather than general row-type unification; compares against a narrower "auto-synthesized marker interface" alternative (reusing docs/51's `InterfaceImpl` emission) that gets the same functional result with zero new language surface. _Specced and shipped in D115: Option 1 (the row constraint) was chosen over the marker-interface alternative and implemented end-to-end (grammar, weaver `__LyricBModeArgs_<template>` record synthesis + A0047 diagnostic, formatter), with `Auth.Aspects.ValidateKey` converted off `@inline_template` as the ecosystem proof-of-value. Q-row-001–005 all resolved — see D115. D118 fixed a pre-existing gap where aspect `requires:`/`ensures:` referencing `args.<field>` was never enforced at runtime (in either C-mode or B′-mode), then retired `@inline_template` from every other field-accessing ecosystem library aspect across `lyric-web`, `lyric-validation`, `lyric-mq`, `lyric-ws`, `lyric-grpc`, `lyric-storage`, and `lyric-lambda`._
- `docs/57-stdlib-ecosystem-library-review.md` — audit (2026-07) of `lyric-stdlib/` and all 26 ecosystem libraries for FFI-idiom currency (`import extern`/`.new()` adoption), MSIL/JVM/native/local backend parity, aspect-idiom currency, and test coverage. Headline finding: type-checker support for `import extern` + `.new()` landed in commit `a64e649` (2026-07-03) but `docs/47`/`docs/48` status headers still say "deferred," so zero stdlib or ecosystem code has adopted it yet and `import_extern_self_test.l` isn't wired into CI. Catalogues a constructor-wrapper → `.new()` migration backlog, JVM/backend stub gaps (lyric-resilience JVM kernel, lyric-storage S3/Azure, lyric-mq/lyric-jobs broker backends, lyric-search), a stale `lyric-cache/src/cache_aspects.l` header claiming the aspect weaver is unshipped, stdlib core-I/O test gaps (`file.l`/`directory.l`/`http.l` have no dedicated test file), and missing `Lyric.Testing` mocks (Db/Jobs/Search/i18n/Ws). _Unbacked — see §7 for suggested rollout order; no decision-log entry yet._
- `docs/58-wire-templates-sketch.md` — proposes a library-to-consumer DI extension mechanism motivated by `lyric-web` needing typed, overridable config for static files, error handlers, and an ordered middleware pipeline: **config templates** (`pub config` + `from`, relaxing `G0008` for a template form), **`contributes[T]`** ordered multi-value wire bindings (Dagger-multibinding-shaped, not Spring's reflective collection autowiring), and **wire templates** (`pub wire` + `include` — no separate `wire template` keyword, per D051's "one keyword, different modifiers" precedent already applied to aspects — modeled as "a parameterized function from `@provided` inputs to `expose`d outputs, spliced textually — never a runtime container"). Generalizes the aspect-template (`docs/26` §18) "library declares, consumer instantiates with local overrides" idiom beyond `around` advice. Concludes wire templates are **precompiled only** — no C-mode/source-splice analog — because every extension point is nominally typed by the module author up front, unlike aspects' `matches:`-induced opaque `args` shape; `@cfg` inside a template is therefore never a consumer-facing axis, only runtime config toggles are. _Specced and implemented in D121: `Lyric.WireExpand` (`lyric-compiler/lyric/wire_expand/`) expands all three pieces before type checking on both backends (Q-wire-001 → open + `sealed` opt-in; Q-wire-002 → scope propagation, no auto-re-expose); the MSIL wire bootstrap/accessor ABI (#5021) was fixed alongside so wires are callable on both targets. Verified by `wire_expand_self_test.l` (expander unit), `wire_templates_self_test.l` (runtime, both targets), `config_templates_self_test.l` (runtime, dotnet — the docs/58 config-template/wire-embedded layering's JVM lowering is a separate follow-up, tracked in #6213; base module-scope `config { }` blocks now emit on JVM via #3228, covered by `config_block_self_test.l` on both targets)._
- `docs/59-compiler-stdlib-deep-review.md` — deep audit (2026-07-10) of the self-hosted compiler and standard library: silent-miscompile findings on both backends (MSIL restored-interface signature-encoder mismatch; JVM match-arm pattern-bind shadowing, compound-assignment `String`/`Float` holes, dual `Byte` representations), type-checker `TyError` degradation and monomorphizer gaps, an FFI capability matrix quantifying what blocks retiring `@externTarget` (property access ~24% of kernel externs, value-type receivers, async unwrap, out/ref; ~54% migratable today but seed-blocked by #5167), stdlib kernel three-tree parity breaks (five phantom `_kernel_jvm` classes leave `Std.Http`/`Std.HttpServer`/`Std.Path`/`Std.Format` non-functional on JVM), public-API consistency/consolidation findings (incl. a `Std.Log` structured-fields panic), MSIL↔JVM duplication with demonstrated one-sided-fix divergence, ~40k lines of orphaned numbered backend self-tests, and a banded remediation plan. _Unbacked — audit; see §10 for the remediation order; no decision-log entry yet._
- `docs/60-build-defines.md` — compile-time *value-injection* mechanism (the substitution counterpart to `docs/24`'s `@cfg` erasure): a `@build_const("K")` annotation on a module-level `String` `val` whose initializer literal doubles as a dev-checkout fallback, fed from a `[build.define]` manifest table + repeatable `--define K=V` CLI flag (CLI over manifest over auto-injected well-known `version`/`target`/`build_profile` defines), substituted into the AST as a `String`-literal node in the `pipeParseAndErase` stage beside `applyCfgErasure` — no backend codegen changes. Generalizes D127's runtime `LYRIC_BUILD_VERSION` env-var version workaround into a compile-time, self-hosted, AOT-trim-safe constant. Recommends the annotation form over an `env!`-style `buildValue(...)` intrinsic (no in-source fallback, new resolver/formatter surface). Resolves Q-BD-001–Q-BD-009 (String-only v1; build-private cross-package like features; reproducible-by-construction since the bootstrap byte-compare supplies no defines; no source-injection surface — values are literal AST nodes, never re-parsed; and a synthesized-into-root `Std.BuildInfo` layer that unifies docs/24 Q-features-003). _**M1a shipped** (PR #5869): the `@build_const` substitution pass (`Lyric.BuildDefines`) + `lyric build --define KEY=VALUE` for single-file `--target dotnet`, diagnostics F0030–F0032. Project-path/JVM/native/manifest/well-known-defines/`Std.BuildInfo` are follow-ups (#5852). Extends docs/24 (D045) Q-features-004; decision-log entry lands with the full design._
- `docs/61-https-tls-http-versions.md` — HTTPS/TLS support across client and server on all three targets: `Std.Tls` module (PEM-only cert/key loading), `HttpClientBuilder` TLS surface, dual-key insecure policy (`withInsecureSkipVerify()` + `LYRIC_TLS_ALLOW_INSECURE`), h2-or-lower client default on both targets, `TlsServerConfig` with v1 mTLS, JVM server TLS (the JDK `HttpsServer` kernel, replaced by the shared driver in D789; Undertow for `lyric-web` until docs/73 S6), a pure-Lyric sans-IO HTTP protocol engine (`Std.HttpEngine`) replacing the dotnet `HttpListener` (TLS via `SslStream` transport kernel; h2 implemented once in the engine, ALPN-only), and OpenSSL 3.x-dynamic as the native TLS seam. _Specced in D128; implementation tracked under epic #5874. Open questions Q-TLS-001–Q-TLS-006._
- `docs/62-jsonrpc-mcp.md` — JSON-RPC 2.0 and Model Context Protocol libraries: `lyric-jsonrpc` (strict cross-target JSON value model, since moved to the stdlib as `Std.JsonValue` in D145, symmetric `RpcPeer` over an `RpcTransport` seam, NDJSON + Content-Length stdio framings; the peer and framings moved to the stdlib as `Std.JsonRpc` / `Std.JsonRpc.Stdio` in D204 and the library was removed) and `lyric-mcp` (originally speced for MCP 2025-06-18, now superseded by docs/64's 2026-07-28 migration; stdio transport first, streamable HTTP on lyric-web SSE second), plus the lyric-ws dotnet backend completion (#778, pure-Lyric RFC 6455 over `Std.TcpHost`) and the `Std.Hash.sha1OfBytes` / `Std.Process` piped-spawn stdlib seams they need. First consumer: cloud-agents' in-container permission-callback MCP server. _Specced in D129; jsonrpc + mcp-stdio + ws dotnet backend implemented (JVM gaps tracked in #6118–#6124, #6127, #6133–#6136); streamable HTTP milestone 2 open (now docs/64 §4, Phase B), plus Q-RPC-001/002, Q-WS-001. Q-MCP-001 (sampling) superseded — 2026-07-28 deprecates the target outright; Q-MCP-002 (long-blocking tools) addressed by docs/64's `input_required` pattern; Q-MCP-003 (OAuth) stays open._
- `docs/63-build-profiles-and-debugger.md` — build **profile** (`--debug`/`--release`) and output **shape** (`--shape portable|standalone|aot`) as axes distinct from each other and from `--target`, plus the debug-information emission and debugger architecture the split unblocks. Documents that `--release` today selects a *packaging mode* (self-contained Native AOT via `Lyric.Release`), not an optimization/symbol profile — conflating optimize/strip/self-contain/AOT into one flag — and that **no target emits any debug information** (no PDB or PE Debug Directory on MSIL, `SourceFile` but no `LineNumberTable` on JVM, no `-g`/DWARF on native), while the front-end `Span` data that a debugger needs never reaches any backend IR and the middle end (weaver `synSpan()`, contract elaborator, `Lyric.Mono` renaming) actively destroys source fidelity. Settles three framing decisions: a **clean break** on `--release` (no deprecation window; `[build] kind = "aot"` becomes hard error `F0042`), profile and shape as **independent axes** (unlocking the currently-unreachable optimized-portable-DLL and debuggable-AOT combinations), and a **hybrid staged** debugger emitting both host formats and `LyricSourceMap` side tables from one span pass — thin host-debugger shim first, Lyric-aware DAP *proxy* later, never a JVMTI/ICorDebug agent. Bands B0–B7 in §9 (B0 flags alone; JVM debug info before MSIL/native, per §9.2). _Band B0 shipped and codified in D132 (profile/shape axes, `--shape` + sugar, `[build] shape`/`profile`, gates re-scoped onto `usesPackagingPipeline`, F0040–F0044, clean break on `kind = "aot"`). Band B1 slices 1–2 shipped in D-progress-804 (§9.7): diagnostics carry the real source path (single-file builds) or package label (project builds, parse-phase gap closed too); the JVM backend emits a real `SourceFile` attribute for single-file and single-package-project builds. B1 slice 3 (#6282's multi-file per-file-parse rewrite) and slices/bands B2–B7 remain open. Open questions Q-BP-001–Q-BP-011._
- `docs/64-mcp-2026-stateless-migration.md` — migration plan for `lyric-mcp`/`lyric-jsonrpc` from MCP spec revision `2025-06-18` (docs/62/D129) to `2026-07-28`, the largest protocol revision since MCP launched: stateless core (removes `initialize`/`initialized` and `Mcp-Session-Id`; `server/discover`), `input_required` multi-round-trip results (resolves docs/62's Q-MCP-002 for long-blocking permission-prompt tools — cloud-agents' actual motivating use case), streamable HTTP transport updated for the new `Mcp-Method`/`Mcp-Name` header contract and `ttlMs`/`cacheScope` cache metadata (the docs/62 §5.3 "milestone 2" that was never built), and a Tasks extension (poll-based `tasks/get`/`cancel`). Explicitly scopes OAuth/auth-hardening (RFC 9207, DCR, CIMD) **out** — those SEPs harden an existing OAuth 2.1 implementation, and `lyric-mcp` has never had one (Q-MCP-003 stays open). _Phase A (stateless core) specced and implemented in D133 (59/59 `--target dotnet`); Phases B (streamable HTTP) and C (Tasks) remain open. Per-request `_meta` version/capability negotiation was considered but not implemented — no known consumer needs it (deferred, #6344)._
- `docs/65-ui-library-sketch.md` — UI library design: one model-view-update application model for desktop and web (`lyric-ui`, `lyric-forms`). Screens are five enforced layers (domain / ports / logic / effects / view) with effects returned as data; a general `[layers]` language feature plus a stdlib `@pure`/`@io` classification enforces the separation; a closed set of semantic widgets renders through a small TypeScript host runtime (the one accepted non-Lyric UI component); hosts are server-driven web over `lyric-ws` first, desktop webview second, client WASM via the native backend later. Covers composition (router-owned screens, explicit nesting, dialogs as effects), the `View` diff/patch protocol with input versioning, and `@generate(Forms.Derive)` form derivation. _Specced in D137; phases U1 (pure core, `lyric-forms`, `examples/ui-customers/`) and U2 (server-driven web host + TypeScript runtime) implemented on MSIL (#7373) and JVM (#7378, D139); U5 (desktop webview host on the loopback web host, D162, over `@library` C bindings D158 and `Std.Ffi` C strings D161) implemented on MSIL and JVM; §15 records the compiler gaps the first implementation surfaced (cross-package generics, record `.copy`) and the fixes that resolved them (#7215, #7250, D-progress-970); open questions Q-UI-001–Q-UI-011 all resolved (Q-UI-001–010 in D138: keyed event paths, session resume/eviction, `FieldPath`/`DraftRows` implemented; `Ctx`, purity rules, generator schema v2, `raw` feature gate, JVM desktop binding and runtime schema generation recorded as designs)._
- `docs/66-ffi-generic-instantiation-boundary.md` — scoping investigation for the MSIL auto-FFI/extern-binding path's handling of generic instantiation at the FFI boundary (originally filed as one suspected root cause across seven issues). Splits it into four independent erasure gaps rather than one: (1a) a bracket-suffixed extern-type alias erased to `MObject` at a parameter/return position of an unrelated `@externTarget` member (not its own generic-declaring-type receiver); (1b) the same erasure where the concrete type is `ByRefLike` (`ReadOnlySpan<T>`), where boxing to `object` is illegal CIL, not just lossy; (2) the strongly-typed lambda→delegate ABI's contravariance mismatch against `emitGenericExternMember`'s erased-`<object,…>` convention, plus delegate-ctor builders that only construct `Func`/`Action`, never a named BCL delegate type; (3) Lyric's own `List[T]`/`Map[K,V]` local-variable type-hint (`collExpect`) being a single ambient value clobbered by any unannotated `val` instead of a per-local inferred type. A fifth issue in the original batch (`#5624`) turned out to be an unrelated backend-hygiene omnibus sharing only a tracking label, not a mechanism. _Unbacked — exploratory scoping doc, linked from docs/42 §7 (Q-MD-006) and docs/50. Gap 1a shipped in this doc's introducing PR (`externTargetBracketGenericInstMsil` + an `argFqnToMsil` value-type-tagging fix, closing `#6029`'s explicit-`@externTarget`-path half); Gap 1a's own auto-FFI direct-assignment-sugar follow-up also shipped, in D-progress-1005 (`#7444`: `argTyToSig`/`Mdr.scoreSigType`/`argCoercionInsns` arms plus an `externSetterCoercion` `MCastclassGeneric` fix for the common untyped-local case). Gaps 1b/2/3 are scoped design directions only, filed as their own follow-up issues, not implemented._
- `docs/67-native-graphics-plan.md` — implementation plan for native graphical programs (windowed apps, GPU, games) on `--target native`: audits the gaps (`Float` lowered to `double` on MSIL and native — JVM already 32-bit since D-progress-464; records/unions always heap+ARC on native, `List`/`slice` 8-byte cells, no C-layout structs, no Windows target), proposes language changes (32-bit `Float`, by-value records and small unions, `array[N, T]`, a copy-on-write value-semantic `buffer[T]` over a structural `Plain` marker, `foreign record` in kernels, `@userdata` callbacks, component-wise derives on homogeneous numeric records) and libraries (`lyric-window` on SDL3, `lyric-gpu` on `webgpu.h`/wgpu-native, `lyric-text`, `lyric-draw`, `lyric-game`, a native `lyric-ui` host), `lyric bindgen`, headless golden-image CI, and phases G0–G10. _Specced in D155 (G0 done: Q-GFX-001–004 resolved — copy-on-write `buffer[T]`, 32-bit `Float`, `webgpu.h` via wgpu-native, homogeneous-record derives; `docs/01` specifies the features as not yet implemented; `docs/00`/`docs/04` revised). Q-GFX-005–010 resolved in D156/D157 (D157 supersedes D156 item 4: records without `var` fields are values, records with `var` fields have identity on every backend, pinned by `record_semantics_self_test.l`; an explicit mutable-record marker is a follow-up). Phases G1–G10 open. G9's core Windows target (`x86_64-pc-windows-msvc`: Win32 runtime twins, Microsoft x64 C ABI, `lld-link`, Windows CI job) is D205, its child processes D208, its sockets and TLS (Winsock, Schannel) D209, and its compiler-hosted native self-tests, AddressSanitizer and long paths D213, and its graphics libraries (`@cfg(target_os)`, per-data-model bindings, Windows prebuilts, the Win32 surface) D219._
- `docs/68-structured-tasks-sketch.md` — structured-tasks sketch: a first-class `Task[T]` type for `spawn` handles (the checker types them as the callee's result today, which made generics over a handle specialise over the wrong type, nichobbs/lyric-lang#8026), `spawn` allowed only inside a `scope { }` with handles that cannot escape it (V0034/V0035), a small `Std.Task` API (`waitFor` bounded and repeatable, `isDone`, `cancel`, `awaitAll` for the `Promise.all` case, `awaitAny`), `runWithin` kept as the explicit abandon-on-timeout tool, per-backend lowering, and a migration path. Keeps §7.1's in-place await. _Partly implemented: `spawn` only inside a `scope` (V0034) shipped in D165 and the built-in `Task[T]` handle type (checker, mono, MSIL, JVM) in D166; the `Std.Task` API (`waitFor`, `isDone`, `cancel`, `awaitAll`), V0035 and the native backend are an unbacked sketch with open questions Q-TASK-001–008 (Q-TASK-003 resolved in D166)._
- `docs/69-plugins.md` — plugin architecture without reflection: applications declare typed **plugin points** (host calls plugin) and **capabilities** (plugin calls host, optionally with a grant record whose `requires:` guards the host checks), plugins are `@plugin` records that implement points and hold capability clients, and `Lyric.PluginExpand` generates the codecs, clients, servers, dispatch and the plugin's `main`. Untrusted plugins run in **process mode** (JSON-RPC 2.0 over stdio; dotnet, JVM and native payloads) or **wasm mode** (a wasm32-wasi module under `wasmtime run` with no filesystem, environment or network); hosts use `Std.Plugin` on dotnet, the JVM and native; `lyric plugin pack|check|sdk` packs directory artifacts and generates C#, Java and TypeScript SDKs. Source generators (docs/40) are the first plugin point. _Accepted in D204 (which also moved the JSON-RPC peer into the stdlib); surface, protocol, encoding, artifacts and host API in D207 (with implementation notes); diagnostics K0000-K0014 plus load codes K0101-K0103. Protocol points (supervised `ProtocolSession`, routing through grants with `<C>As`, the LSP example in `examples/plugins/lsp`) and the `contributes[T] each`/`key` wire forms shipped in D228 (phase P4). Trusted in-process mode (§10, Q-PLG-009: no unloading) shipped in D231 (`Std.Plugin.Trusted`, `trusted` payloads, `--shape plugin`). WIT-typed components hosted in-process by wasmtime (§9.3, Q-PLG-001) shipped in D247 (phase P5): `--shape component` generation with a `plugin-type-hints` export, per-capability `<C>CallErrorWire` variants, K0013/K0014, `ComponentPayload` and `lyric plugin pack --targets component`, and `Std.PluginWasm.inProcessWasmRuntime()` (the `lyric-rt` `lyric_wasmhost` shim, which `dlopen`s libwasmtime 49) opted into through `PluginHostConfig.componentRuntime`; Windows hosts are #8542. Signing (Q-PLG-006) and per-application catalogues (Q-PLG-007) are specced in D248 and shipped (phases P7/P8; D263 narrows listing paths to printable ASCII, D264 the host surface, D265 the catalogue surface): `Std.Ed25519` (pure Lyric), `Std.PluginSign` (`plugin.sig`, `verifyArtifact`), load-time verification in `discoverPlugins` through `PluginHostConfig.trust` (K0105-K0110), `Std.Zip`, `Std.PluginCatalogue` (`updateCatalogue`, `installPlugin`, K0120-K0123), and `lyric plugin keygen`/`sign`/`verify`/`catalogue`/`install`/`pack --sign-key --zip`; restored (registry and git) source generators run from signed artifacts whose key id `lyric.lock` pins (D266)._
- `docs/70-typed-ir-and-package-interfaces.md` — compiler restructure from the 2026-10 review of the "checker accepts, backend fails" bug class: per-file imports (the text merge of multi-file packages is replaced by separately parsed files; transitive D141 visibility removed in favour of `pub use`), one resolver (`Lyric.Resolve`) binding every name to a `SymbolId` from a stable `DefPath`, no wildcard type (`TyParam`/`TyInfer`, `TyError` only with a diagnostic, an I0001 gate), a typed IR (`Lyric.Tir`, verified after every pass) that the checker produces and every later stage consumes, declaration expansion (derives, weaving) before body checking, backends that lower TIR without inference or name lookup (ported native, JVM, MSIL), checked package interfaces (`Lyric.Iface`, deterministic binary, contracts/ranges/invariants as data, hidden exports, per-target linkage table) replacing synthesised-source contract metadata, and cross-package contracts (caller-side `__lyric_pre_<f>` checks blaming the caller and naming the callee's clause; the verifier's call rule over imported contracts). Assesses and declines plugins as the contract mechanism. _Accepted in D267; supersedes docs/45 phases 2-5, docs/19 §4 step 2 and §8, and D141's transitive rule. Phase 1 (checker strictness: T0211, T0212, qualified-type and receiver checks, LSP import origins, the `testdata/reject/` compile-fail corpus) shipped in D280; phases 2-6 open (§13); open questions Q-TIR-001–Q-TIR-005._
- `docs/71-ecosystem-remediation-plan.md` — ecosystem library remediation (audit of 2026-11-09, state as of 2026-12-02): compiler root causes behind broken backends (fixed), the `stability` manifest field, removal of `NOT_IMPLEMENTED` backends from public APIs, the conformance suites (the separate `lyric-conformance` package, D604) and the extraction of SDK-bound backends to `nichobbs/lyric-ecosystem`. _Accepted in D552; phases 0 to 3 done, phase 4 (extraction) under way; Q-ECO-001 and Q-ECO-003 resolved, Q-ECO-002 open._
- `docs/72-h2-client-role-plan.md` — plan for a CLIENT role on the pure-Lyric sans-IO `Std.HttpEngine.H2Conn` (a role flag on the existing FSM, 31 server-specific sites enumerated, the JVM record-arity constraint), client TLS with ALPN on the dotnet and JVM `Std.TcpHost` kernels, an `H2Client` driver, and on top of it a pure-Lyric gRPC client and JVM server that drop `Grpc.Net.Client`, `Grpc.AspNetCore` and grpc-java from `lyric-grpc`; ten slices with acceptance criteria. _Implemented (proposed 2026-11-17). Slice 1 shipped in D797: `H2Connection` has a client role (`newClientConnection`, `clientInitialBytes`, `openStream`, response and trailer events, client GOAWAY with `H2StreamUnprocessed`, role-gated Rapid Reset), pinned by `http_h2conn_client_tests.l` on dotnet and JVM. Slice 2 (D801) shipped the seeded property and fuzz suite `http_h2fuzz_tests.l` (frame codec, HPACK and `H2Conn` in both roles: chunking invariance, mutation fuzz, bounded work on adversarial input; deterministic from a logged seed, `LYRIC_H2_FUZZ_ITERS`/`LYRIC_H2_FUZZ_SEED` for long runs and replay, run by `scripts/ci/h2conn-tests.sh` and nightly by `stage2-self-test.yml`). Slice 3 (the `Std.Zip` gzip container, `gzipEncode`/`gzipDecode` with a bounded output, RFC 1952) shipped in D798. Slice 4 shipped in D799: `Std.TcpHost.hostConnectTls`/`hostUpgradeClientTls` with ALPN on dotnet, the JVM and native with one signature, `TlsClientTrust` moved to `Std.Tls`, the JVM client `SSLContext` in `Std.TlsClientContext` (shared with `Std.HttpHost`), and the portable `hostReadDeadline` (slice 4b). Slice 5 shipped in D800: `Std.HttpEngine.H2Client` (`lyric-stdlib/std/http_h2client.l`), the pure-Lyric client driver over `Std.TcpHost` and the `H2Conn` client role for h2c and TLS+ALPN on dotnet, the JVM and native (one lock per connection, a mailbox per call, a timer task per connection for deadlines and keepalive (D1508), flow control with consumer-paced window credit, cancel, GOAWAY, optional keepalive, close that interrupts a blocked read), tested in `http_h2client_tests.l` and against `nghttpd` in `http_h2client_interop_tests.l`, both run by `scripts/ci/h2conn-tests.sh`. Slice 6 shipped in D802 (the client half): `Grpc.Wire` and `Grpc.Client`, the pure-Lyric gRPC client on `H2Client` for dotnet and the JVM with a pooled channel (FIFO queue past `MAX_CONCURRENT_STREAMS`, GOAWAY replacement, idle close, reconnect backoff, one transparent retry), gzip, the status tables and `Grpc.openChannelWith`; the SDK kernels stay behind the `legacy-client` feature until slice 10. Slice 7 shipped in D803 (the `Std.Http` half and the gRPC client half): native `Std.Http` offers ALPN `h2,http/1.1` and hands an h2 connection to `H2Client` through `h2ConnectOn` (HTTP/1.1 otherwise, on the same connection; `HttpVersion.Http11` pins it; D605 deadline and cancel semantics kept, a 5 ms cancel latency over h2), and `lyric-grpc` builds and passes its client tests on native (`--no-default-features --features native`: 70 tests); the native gRPC server followed in D1509 (#9408): `--target native` has no exception unwinding (D-N-003), so `Std.HttpServerHost.runGuarded` recovers a handler panic there with a `setjmp` recovery point in lyric-rt (`lyric_guarded_call`; locks released, reference counts of the abandoned frames leak, not recovered in scheduler tasks, C callbacks or runtime code), and `Grpc.Server` builds, serves and passes its suites on native. Slice 8 shipped in D804: `Grpc.Server` (`lyric-grpc/src/server.l`), the dotnet h2c server of D287 made portable over `Std.HttpServerHost` and `Std.TcpHost`, replaces the grpc-java `Server` on the JVM (deleted), serves TLS (`Grpc.startHandleTlsAt`, `startTls`), decodes gzip requests under the 4 MiB bound, enforces `grpc-timeout` (`Grpc.requestTimeoutMs` for handlers) and isolates handler panics, tested by `server_h2_tests.l` (both targets) and against grpc-java and `Grpc.Net.Client` as independent clients. Slice 10 shipped in D806: the SDK kernels, `legacy-client`, the `dotnet`/`jvm`/`native` features and the `[nuget]`/`[maven]` tables are gone from `lyric-grpc` (`checkRateLimit` is the `Lyric.Resilience` token bucket on both targets), and the SDK peers and their tests live in `lyric-grpc/interop/`. Slice 9 shipped in D805: client-streaming and bidirectional calls on `Grpc.Client` (`openCall`, `sendMessage`, `halfClose`, `receiveMessage`, `cancelCall`) and `Grpc.Server` (`addClientStreaming`, `addBidiStreaming`: `next()` credits the stream window as it reads, so a handler that stops reading stalls the client at 64 KiB), tested by `streaming_tests.l` (both targets) and, in `lyric-grpc/interop/`, against `Grpc.Net.Client` (client) and grpc-java (client and server). All ten slices have shipped; the native gRPC server followed in D1509 (#9408); the open follow-ups are the TLS and heuristic gaps in #9404, an ACK-flood budget in `H2Conn` (#9397)._
- `docs/73-jvm-pure-lyric-server-plan.md` — plan for replacing the JVM `com.sun.net.httpserver` kernel and the Undertow bindings in `lyric-web` and `lyric-ws` with a shared pure-Lyric server driver over `Std.HttpEngine` and `Std.TcpHost`, so `Std.HttpServer`, `lyric-web` and `lyric-ws` are one code path on every target (native gains h2). Records that there is no shared driver today, that the JVM `Std.TcpHost` kernel (D611) needs hardening first, and the benchmark gate; slices S0 to S9. _S0 (baseline, gates and spikes, `benchmarks/http_server/`, `scripts/ci/http-server-benchmark.sh`) shipped in D780; S1 (`Std.TcpHost` fit for a server) in D621; S2 (`Std.HttpServerHost`, the per-target concurrency seam: `startTask`, `Mutex`, `Semaphore`, `runGuarded`, `WorkerSet`) in D786; S7a (`Ws.startServer` on the JVM is the pure-Lyric kernel over `Std.TcpHost`, D787; `Ws.Kernel.Jvm` stays for `Web.addWebSocket` until S7b); S3 (the shared driver `lyric-stdlib/std/http_server.l` (moved there from `_kernel/` once both platform kernels were gone), no extern, adopted by dotnet; stop contract, `tryNextContext`, per-target connection cap, the dotnet thread-per-connection defect fixed) in D788; S4 (the JVM `Std.HttpServer` is the shared driver, h1 and h2 over `Std.TcpHost`, mTLS, `takeConnection`; `_kernel_jvm/http_server.l` and the JDK `com.sun.net.httpserver` kernel deleted) in D789; S5 (native adopts it, the native kernel is deleted, native serves h2 and the full surface, the driver frees its locks and semaphores, per-connection TLS lock and `TCP_NODELAY` in lyric-rt) in D790; S6 (`lyric-web` serves through `Std.HttpServer` on every target, the Undertow kernel and lyric-web's `[maven]` table deleted, `Web.addWebSocket` over `takeConnection` on the JVM) in D791; S7b and S9 (`Ws.Kernel.Jvm`, `lyric-ws`'s `[maven]` table and every Undertow dependency in code, scripts and compiler fixtures deleted) in D796; S8 (`lyric-ws` hardening: a bounded outbound queue and write timeout D792, connection cap, handshake and idle timeouts D793, `Ws.startServerTls` D794; permessage-deflate decided out of scope and the Autobahn nightly deferred with its blockers, D795) shipped in part, so the plan is complete except S8's Autobahn nightly._
- `docs/74-tir-reference-interpreter-sketch.md` — a reference interpreter over verified TIR (`Lyric.Tir.Interp`) as the executable statement of the source semantics and a differential oracle for the MSIL, JVM and native backends: whole-program behaviour (stdout bytes plus exit code or panic kind and the contract clause blamed) is compared between the interpreter and each target on the existing self-tests, the docs/02 examples and a seeded typed-program generator (deterministic from a logged seed, as `http_h2fuzz_tests.l` is). Scope v1 is the pure fragment (scalars, records, unions, `match`, closures, `Option`/`Result`/`?`, contracts, `List`/`Map`/`String` through the stdlib source and a host-function table); `async`, protected types, FFI and host-dependent results are reported unsupported, never skipped. Phases O0-O6, the first input being the TIR before `mono`; the interpreter is written from docs/01 and docs/08, not from a backend, and is not a verified one. Part of the response to the Rattle comparison in docs/07 and the trusted-base statement in docs/15 §18. _Unbacked sketch; Q-ORACLE-001 to Q-ORACLE-006 answered in §10._

- `docs/75-termination-and-panic-freedom-sketch.md` — termination (`decreases:` measures over recursion and loops) and panic-freedom (`panics: never`) as verifier obligations, from the audit in D1537: `decreases:` and `raises:` are reserved and not parsed today. Phases T0-T4, ending with cross-package measures in the package interface. _Unbacked sketch; open questions Q-TERM-001 to Q-TERM-006._
- `docs/76-native-prebuilt-libraries-sketch.md` — prebuilt Lyric libraries for `--target native`: per-triple static archives of native objects plus ThinLTO bitcode (`--lto`, opt-in) with one `.lyri` per package and a build record, published as one satellite NuGet package per triple with the main package as the commit point, publisher-declared variants (features, defines, profile, contract mode), runtime and codegen ABI versions, a hard dependency-drift check, a prebuilt native stdlib for every triple, and phases N-P0 to N-P4 (covering #10262). _Specced in D1564; phases N-P0 (native separate compilation) and N-P1 (consuming a dependency from its interface and archive, D1570) implemented behind internal switches, N-P2 to N-P4 open._

## Reading order (for Claude)

When picking up cold, follow the README's newcomer order: **00 → 02 → 01 → 03**.
For implementation work consult **05** (phasing) and **06** (open questions).
For "is this in scope?" questions consult **04**.
Numbered docs ≥ 27 are sketches and not part of the reading order;
read one only when working on (or implementing) the slice it specs,
and pair it with its backing decision-log entry (e.g. docs/29 ↔ D048,
docs/30 ↔ D049). When opening a new sketch, link it from the relevant
spec doc's open-questions section and add an entry to the list above.

## Status of Phase 0 deliverables

From `docs/05-implementation-plan.md` §"Phase 0":

| # | Deliverable | Status |
|---|---|---|
| 1 | Language reference v0.1 | Drafted (`docs/01-language-reference.md`) |
| 2 | Decision log | Drafted (`docs/03-decision-log.md`) |
| 3 | Worked examples | Drafted (`docs/02-worked-examples.md`) — 11 examples covering both happy-path and edge cases |
| 4 | Formal grammar in BNF/EBNF | Drafted (`docs/grammar.ebnf`) |
| 5 | Operational semantics for contracts | Drafted (`docs/08-contract-semantics.md`) |
| 6 | Resolution of 12 [TBD] items in §13 of the language reference | Q001–Q010 resolved (see `docs/01-language-reference.md` §13 status table); Q011, Q012 deferred to Phase 3 |
| 7 | MSIL emission strategy | Drafted (`docs/09-msil-emission.md`) |

The language reference is the source of truth for syntax and semantics.
The grammar implements its lexical and syntactic descriptions; if the
grammar and the reference disagree, fix the grammar (or, if a genuine spec
ambiguity is uncovered, fix the reference and append a decision-log entry).

## Working conventions

### Production-readiness standard — no shortcuts, no bootstrap-grade fixes

The goal is a **production-ready compiler, standard library, and ecosystem,
fully self-hosted in Lyric.** This is the bar every change is measured
against. Bootstrap-grade workarounds, "good enough for now" fixes,
temporary hacks, stubbed implementations, and TODO-laden landings are
**no longer acceptable**. Treat the codebase as if it ships to external
users tomorrow.

Concretely, the following are **not acceptable** as a way to close out a
task:

- Hand-routed BCL externs added to plug a stdlib gap "for now" instead of
  a properly audited `lyric-stdlib/std/_kernel/` boundary with the public
  Lyric API on top.
- **Any new F# code at all**, regardless of size or purpose. The legacy F#
  bootstrap compiler has been completely removed. New functionality — domain logic,
  test infrastructure, MSBuild plumbing, "thin shims" — all goes in Lyric.
- "Bootstrap-grade" caveats in commit messages, PR bodies, or docs
  ("we'll do this properly later", "leaving the hand-routed path in
  place for now", "MSIL-only for this release"). If the proper version
  is out of scope for the current PR, file a tracked issue with a
  concrete plan and link it — do **not** ship the shortcut as if it
  were the final state.
- Disabled, skipped, or `Ignore`-attributed tests added to make a build
  go green. Either fix the underlying issue or, if the test is wrong,
  delete it with a justification in the commit message.
- Diagnostics, error messages, or CLI output that are placeholders
  ("TODO: better message", `printfn "%A"`-style dumps, untyped panics).
  User-visible surfaces ship at production quality.
- One-platform implementations (MSIL-only or JVM-only) of constructs that
  the language reference defines for both targets. If parity is genuinely
  out of scope, the gap is a tracked, dated issue — not an undocumented
  silent skip.

- "Make the test pass" patches that paper over a real bug instead of
  fixing it. Reach for the root cause every time.

When in doubt, prefer landing **less scope** at production quality over
landing **more scope** at bootstrap quality. A smaller, fully-finished
slice is always preferred to a broad slice with caveats. If the
production-quality version is genuinely larger than the current task
allows, split the work and ship the slice you can finish properly —
do not ship the bootstrap-grade version of the larger slice.

This standard applies to every directory: the self-hosted compiler
(`lyric-compiler/`), the standard library (`lyric-stdlib/`), every
ecosystem library at the repo root (`lyric-web/`, `lyric-mq/`,
`lyric-auth/`, etc.), and tooling (`lyric-vscode/`, `scripts/`,
`book/`). There is no second-class directory.

### Edits to design documents

- The decision log is append-only and now **one file per entry** under
  `docs/decisions/` (see its `README.md` for the naming + numbering
  convention). `docs/03-decision-log.md` is the frozen historical archive — do
  not append to it. A reversed decision is recorded as a *new* file that names
  the superseded id with a forward link (`Supersedes D-progress-NNN`); the
  archive's own entries stay byte-frozen.
- Open questions (`06`) move to the decision log when resolved.
- Out-of-scope (`04`) entries can move (rejected → deferred → included),
  but require justification per the document's own protocol.

### Keeping docs, book, and progress records in sync

When a compiler feature ships (new CLI command, new language construct,
changed behaviour), update **all three** of:

1. **Language reference** (`docs/01-language-reference.md`) — the authoritative
   spec section for the feature. Add flags, rules, output format, exit codes.
2. **Book** (`book/chapters/`) — at minimum the toolchain table in
   `01-getting-started.md` and the CLI reference in `appendix-b-quick-reference.md`.
   Add or expand the relevant chapter if the feature is substantial.
3. **Bootstrap progress** — add a progress entry as a new file in
   `docs/progress/` (`<YYYY-MM-DD>-<slug>.md`; never append to the frozen log
   in `docs/10-bootstrap-progress.md`), and update the Tier status in
   `docs/10-bootstrap-progress.md`'s status sections for the shipped item,
   correcting any "deferred" notes that are now stale.
   Also update `docs/05-implementation-plan.md` if it contains planning text that
   contradicts what actually shipped.

These updates are part of the task, not optional follow-ups. A task is not
complete until the docs and book reflect the shipped state. Commit them in the
same PR as the feature. If they were omitted from an already-merged PR, create
an immediate follow-up and land it before starting the next task.

### PR hygiene

#### Before creating a PR

1. Fetch the latest `main` and rebase the working branch onto it:
   ```sh
   git fetch origin main
   git rebase origin/main
   ```
2. Resolve any conflicts, stage the resolutions, and `git rebase --continue`.
3. Push (with `--force-with-lease` if the rebase rewrote commits already
   pushed) before opening the PR.

A PR that has conflicts on creation blocks auto-merge and review. Do not
open a PR in a conflicted state.

#### Open PRs as ready for review — do not open as draft

**Supersedes the prior draft-first policy below.** This repo previously
asked sessions to open every PR as a draft and rely on a CI workflow to
auto-promote it to ready once checks passed. That auto-promotion workflow
has proven unreliable in practice (PRs were observed sitting in draft
with green CI and no promotion), which silently blocks the
`claude-code-review.yml` workflow (it only fires on non-draft PRs) and
stalls auto-merge. Until the auto-promote workflow is fixed, **this
repository follows the default harness instruction**: open every new PR
as ready for review (`draft: false` / omit `draft` on
`mcp__github__create_pull_request`, or plain `gh pr create` without
`--draft`).

Practical implications:

- Do the same pre-PR hygiene as before (rebase onto latest `main`,
  resolve conflicts, push) — that part is unchanged.
- Opening as ready means `claude-code-review.yml` fires immediately on
  `opened`, not gated behind a promotion step. Expect review comments
  within 1–3 minutes of creating the PR; see "Polling for PR feedback"
  and "Handling failed review checks" below.
- If you need more iteration time before review should start (e.g. a
  large or exploratory change), it is still fine to open as draft
  deliberately and mark it ready yourself once satisfied — just don't
  rely on any workflow to do that promotion for you anymore.
- When the assigned task spans multiple PRs, each one opens ready
  immediately; move on to the next PR while waiting for review
  feedback on the current one, same as before.

If the auto-promote workflow is fixed in the future, this section
should be reverted to the draft-first policy — until then, treat the
draft-first instructions immediately below as historical context, not
current policy.

<details>
<summary>Historical: draft-first policy (superseded, kept for context)</summary>

> **SUPERSEDED — do not follow.** This is kept for context only; the
> current policy is "open ready for review" above. Everything below this
> line, including the numbered steps, describes the old behavior.

1. **Open every new PR as a draft** (`draft: true` on
   `mcp__github__create_pull_request`, or `gh pr create --draft`).
   This applies even when you are confident the work is done — draft
   status gives you a window to confirm CI is green, conflicts are
   absent, the diff is what you intended, and the title/body
   accurately describe the change.
2. **Iterate in draft.** Push any follow-up commits — rebase fixes,
   review-feedback fixes, additional commits in the same logical
   chunk — while the PR is still a draft. Auto-merge can be enabled
   on a draft (it just won't merge until the PR is marked ready).
3. **Automatic promotion to ready** — The CI workflow automatically marks
   the PR ready for review once the build and test suite pass, subject to
   quality gates. When all gates pass:
   - All required checks passed
   - PR is still in draft status
   - Branch is rebased clean on `main` (no merge conflicts)
   - The workflow calls the GitHub API to promote the PR

   **Quality gates verified before promotion:**
   - **Automated:** Build and test CI has passed (the `success()` guard
     ensures this).
   - **Automated:** Branch is rebased clean on `main` (no merge conflicts).
     The auto-promote step checks `mergeable_state` and skips promotion
     if conflicts are detected.
   - **Manual:** The diff matches the PR description (no stray debug commits
     or half-finished work-in-progress).
   - **Manual:** You are not planning further pushes before review. If you
     realize you need to iterate more after CI passes but before promotion,
     re-draft the PR manually via GitHub ("Convert to draft") and push
     additional commits.

This allows automatic promotion without reliance on manual handoff,
while preserving all quality gates needed to ensure review happens
on validated, conflict-free code.

Why draft-first with automatic promotion matters:

- The `claude-code-review.yml` workflow is configured to fire only on
  non-draft PRs (`types: [opened, synchronize, ready_for_review]` +
  an `if: github.event.pull_request.draft == false` guard).  The
  auto-promote step triggers this review run once the build passes,
  ensuring review feedback is focused on code that has already passed
  automated validation and is in a stable state.
- A draft PR is a clear signal to humans skimming the PR list that
  the author is still iterating on it. Once CI passes and the workflow
  promotes it, ready status signals "this code is validated and ready
  for human review."
- Workflow-based promotion removes manual handoff friction while
  preserving validation gates: code must pass all automated checks
  (CI, merge conflicts) before entering the review phase.

When the assigned task spans multiple PRs, each PR follows this
lifecycle independently: open as draft, iterate, and the workflow
will automatically promote to ready once CI passes. Move on to the
next PR while waiting for review feedback on the current one.

</details>

#### After creating a PR

After opening a PR, check whether GitHub reports merge conflicts (the
"This branch has conflicts" banner). If it does:

1. Fetch and rebase:
   ```sh
   git fetch origin main
   git rebase origin/main
   ```
2. Resolve conflicts, stage, and `git rebase --continue`.
3. Push with `--force-with-lease` to update the PR branch.

Repeat until GitHub shows the branch as mergeable. If auto-merge was
enabled before the conflict appeared, re-enable it after pushing the
resolution.

#### If CI checks haven't started, suspect conflicts first — don't wait

When you open a PR (or push to one) and the expected status checks
(`claude-review`, build, tests, etc.) do **not** appear within ~30
seconds of the push landing, the overwhelmingly common cause is a
**merge conflict with `main`**. GitHub's checks don't run on a PR
that can't be merged — and **no `<github-webhook-activity>` event
will ever arrive** for a workflow that was never queued. Waiting
on webhooks in that state is waiting forever.

Be proactive. The moment a check looks stuck, **don't sit on
webhooks** — go check the PR state directly:

```sh
git fetch origin main
git log --oneline HEAD..origin/main   # is main ahead?
```

Or, via the GitHub MCP, call
`mcp__github__pull_request_read` with `method: "get"` and inspect
`mergeable` / `mergeable_state`:

- `mergeable: false` or `mergeable_state: "dirty"` → the PR has
  conflicts. Rebase onto `main`, resolve, force-with-lease,
  re-poll.
- `mergeable_state: "unknown"` → GitHub is still computing.
  Re-poll once after a few seconds; if it stays `unknown` for
  more than a minute it usually means a conflict is being
  detected.
- `mergeable_state: "behind"` → branch is out of date but not
  conflicted. Rebase and push.
- `mergeable_state: "blocked"` → mergeable but blocked by a
  required check or review (different problem; see the review
  loop below).
- `mergeable_state: "clean"` and no checks → the workflow
  trigger may not match (paths filter, branch filter, draft
  state). Investigate `.github/workflows/` rather than waiting.

Decision rule: **if a check that was expected hasn't started
within ~30s, actively diagnose. Do not wait for a webhook that
will never fire.** Always check first:

1. Is the branch in conflict? (most common)
2. Is the PR a draft when the workflow only fires on ready PRs?
3. Did a paths/branches filter exclude the change?
4. Did the workflow fail at the setup/parse stage before queuing
   any job?

Resolve whichever one applies, push, and only **then** lean on
webhook events. Treat a silent CI as a problem to investigate
immediately, not as a state to wait through.

#### Watching an open PR

Treat **any of these signals** as a cue to fetch `main` and rebase
the open PR:

- A `<github-webhook-activity>` event arrives mentioning the PR (in
  particular: a new push or a CI failure on a PR that previously
  passed).
- A `<github-webhook-activity>` event shows the `claude-review`
  check completing — whether it passed or failed.  A failure means
  REQUIRED findings were raised; see "Handling failed review checks"
  below.
- The user pings the session about an open PR.
- A `git status` / `git fetch` shows new commits on `origin/main`
  while you have an open PR on the current branch.
- You've just resumed a session and the current branch has an open
  PR.

Action:

```sh
git fetch origin main
git rebase origin/main
```

If conflicts appear, resolve them in line with the existing rebase
instructions (stage, `git rebase --continue`), build, run the
impacted test suites, then `git push --force-with-lease`.  Open
PRs that have gone stale because of unrelated docs / progress-log
churn on `main` are the typical case — renumber any
`D-progress-N` entries that collide with main, keep both the
incoming and your-branch entries, and delete only your own
duplicate hunk.

If you only need to verify the surface state without fetching, the
GitHub MCP `mcp__github__pull_request_read` tool with `method:
"get"` reports `mergeable` / `mergeable_state` directly.

#### Polling for PR feedback (review comments, claude-review)

Comment-polling timing matters.  Three separate surfaces exist
on `mcp__github__pull_request_read`, and they don't overlap:

- `get_review_comments` — line-level review threads (PR diff
  comments).
- `get_reviews` — formal review submissions (Approve / Request
  Changes / Comment with body).
- `get_comments` — **issue-level comments on the PR body**.
  This is where the `claude-review` workflow posts its summary.

Treat them as three independent buckets — one being empty does
**not** mean there's no feedback.  In particular,
`claude-review` posts to `get_comments`, not the review surfaces.

Timing:

- The `claude-review` check fires *after* the PR is opened and
  takes 1-3 minutes to land its comment.  An immediate poll
  after `create_pull_request` will show `[]` because the review
  hasn't run yet.
- Re-poll `get_comments` when the `claude-review` check run
  transitions from `queued` / `in_progress` to `completed`
  (the `<github-webhook-activity>` event for that check
  completing is a clean trigger), or when the user pings the
  session about review feedback.
- If you've polled once and seen `[]` while CI was pending,
  poll again at least once more after CI completes.  Don't
  declare "no review feedback" until every relevant check is
  `completed` and all three comment surfaces are empty.

#### Handling failed review checks (review:changes-required)

The `Claude Code Review / claude-review` workflow is a required
status check.  When it finds **REQUIRED** findings it:

1. Creates a GitHub issue per finding, labeled `pr-N` and
   `review-finding`, so findings are never lost across commits.
2. Posts a summary comment on the PR linking every issue number.
3. Applies the `review:changes-required` label to the PR.
4. **Fails the workflow**, blocking auto-merge.

The reviewer only files and closes issues and writes its summary to a
file; the workflow itself posts that summary and sets or clears
`review:changes-required` from the open `pr-N` issues carrying
`**Severity:** REQUIRED`.  If neither the Sonnet nor the Haiku attempt
writes a summary, the workflow posts an "Automated review did not
complete" comment and fails the check; its "Report denied tool calls"
step lists any tool calls the allow-list refused.  That is a workflow
problem, not a finding against the PR.  A PR that edits
`.github/workflows/claude-code-review.yml` cannot be reviewed by it
(claude-code-action only runs a workflow identical to the default
branch's); the workflow posts an "Automated review skipped" comment and
does not fail the check for that reason.

When you are subscribed to a PR (`subscribe_pr_activity`) and the
`claude-review` check fails, treat it as a full work item, not a
notification to skip:

1. **Read the summary comment** (`get_comments` on the PR) and
   the linked issues (`gh issue view <n>`) to understand each
   finding.
2. **Fix every REQUIRED finding** in code.  When the fix lands in
   the *same* PR before merge, the review workflow auto-closes the
   finding on the next `claude-review` run (it detects the finding
   is gone from the new diff).  When you push fixes *after* a PR has
   merged, or when a finding turns out to already be fixed on `main`,
   the auto-closer cannot see them — close the issue manually
   with a one-line comment pointing at the fixing commit / PR.
3. **Commit and push** the fixes.  The push triggers a new
   `claude-review` run automatically (the workflow fires on
   `pull_request: synchronize`).
4. **Wait for the new run** (1-3 min).  A
   `<github-webhook-activity>` check-run event signals completion.
   If it passes (no `review:changes-required` label), auto-merge
   resumes.  If it fails again, repeat from step 1.
5. **SUGGESTION findings** are tracked as issues too but do not
   block merge.  Address them if they are low-effort or if the
   user asks; otherwise note them for follow-up.

Do **not** push empty commits or trivial no-op changes to get the
check to pass — fix the actual underlying issues.  If a REQUIRED
finding is incorrect or based on a misunderstanding of the
codebase, comment on the GitHub issue explaining why, then ask the
user whether to override it.

Re-poll `get_comments` after each new push to confirm the review
verdict changed.  Declare the review loop done only when:
- The `review:changes-required` label is absent from the PR, AND
- The `Claude Code Review / claude-review` check shows green.

#### Closing the originating issue when a PR merges

The auto-close logic above only runs against review-finding
issues (the `review-finding`-labeled ones the review workflow creates).
**Issues that originated *outside* the review loop** — e.g. the
hand-authored CRITICAL / HIGH / MEDIUM / LOW tickets like #311,
#316, #345, etc. — are *not* touched by the workflow, even when a
PR explicitly fixes them.

When you watch a PR through to merge, close every issue it
addresses immediately after the merge webhook fires:

1. Identify the originating issues — the PR description's
   "Closes #N" / "Fixes #N" lines, plus any issues the PR body
   references in its "Cross-references" / "Related" sections.
2. For each, call `mcp__github__issue_write` with
   `method: "update"`, `state: "closed"`, and
   `state_reason: "completed"`.
3. Follow with `mcp__github__add_issue_comment` carrying a
   one-paragraph note that names the merged PR and summarises how
   it was fixed (the fix, not the diff).  This makes the issue
   self-explaining when someone lands on it from a search.
4. If the PR only partially addresses the issue (the typical
   parent-issue case — e.g. #318 covering 24 libraries while the
   PR ships tests for two), leave it OPEN and add a status comment
   listing what's done and what remains.
5. For review-finding issues that addressed concerns the merged
   PR fixed *after* the auto-close window (or were already stale
   on `main`), close them manually with `state_reason: completed`
   and a comment pointing at the resolving commit or the existing
   state on `main`.

Do this as part of the same turn that handles the merge webhook
— don't wait for a separate "tidy issues" pass.  The audit
runs cleaner when an open issue list always reflects in-flight
work, not historical bookkeeping debt.

### No F# code allowed

**The repository has been fully transitioned to the self-hosted compiler. F# is completely gone.**

**No F# code.** This is absolute. All production surface — compiler, standard library, ecosystem libraries, tooling — is written in Lyric (`.l`). Any new files or changes must be implemented in Lyric. Do not introduce any F# code or shims under any circumstances.
is ready, at which point the F# file is deleted.

**Production-grade self-hosted, not bootstrap-grade anything.** The
project standard is that every shipped feature works end-to-end
through the self-hosted toolchain, with production-quality
diagnostics, documentation, tests, and parity across MSIL and JVM
targets. "Good enough for bootstrap" is not a deliverable level;
either ship the production-quality slice, or split the work and
ship the slice you can finish properly.

Rules for where new code goes:

- **New stdlib modules** → `lyric-stdlib/std/<module>.l` (public) and
  `lyric-stdlib/std/_kernel/<module>_host.l` (externs, only when a BCL
  boundary is unavoidable, and the externs are declared with
  `extern type` / `extern package` in Lyric — not via an F# host
  shim).
- **New CLI logic** → implement in `lyric-compiler/lyric/<feature>.l`
  (as a `Lyric.<Feature>` package).  The AOT entry-point project
  (`bootstrap/src/Lyric.Cli.Aot/`) trampolines into the Lyric-emitted
  `Lyric.Cli.Program.main`, so new commands land in
  `lyric-compiler/lyric/cli/cli_main.l`'s dispatcher (the `Lyric.Cli`
  package lives in `lyric-compiler/lyric/cli/`).
- **New externs** → `lyric-stdlib/std/_kernel/` only, via `extern type`
  / `extern package` in `.l`. No `@externTarget` declarations pointing
  at F# host code.
- **New self-tests** → `lyric-compiler/lyric/<package>_self_test.l`
  (or wherever the package lives). Discovery is Lyric's job; do not
  add an F# runner shim.
- **New ecosystem-library code** → the appropriate `lyric-*/` root
  directory in `.l`.

### Style

- No emojis in any file unless the user asks.
- No new markdown documents unless the user asks for one.
- Prefer editing existing files to creating new ones.
- Don't write code comments that restate what code does — only comments
  for non-obvious *why*.

### Formatting — run `lyric fmt` before every commit

Before committing, run the **self-hosted** formatter over every `.l`
file you changed:

```sh
# after `make lyric` (gives ./bin/lyric):
for f in $(git diff --name-only --diff-filter=ACM -- '*.l'); do
  ./bin/lyric fmt --write "$f" || echo "SKIPPED (unsafe to format): $f"
done
```

`lyric fmt` (the self-hosted formatter in `lyric-compiler/lyric/fmt/`) is
the single source of truth for Lyric source layout. Key properties:

- It **auto-fixes** a file's plain `//` module-level header block to the
  canonical `//!` form (the language reference, §1.3, makes `//!` the
  inner/module doc form; a plain `//` banner before `package` is
  otherwise discarded by the AST). A `///` before `package` is a P0020
  parse error (no item to document) — `fmt` refuses such a file rather
  than auto-fixing it; change the `///` to `//!` yourself.
- It is **loss-checked**: `--write` re-parses its own output and
  **refuses to write** (non-zero exit, prints the reason, leaves the file
  untouched) if formatting would drop a comment, a contract clause
  (`requires:`/`ensures:`/…), or any token such as a `pub` modifier or
  identifier, or if the input or output does not parse cleanly. See
  `Lyric.Fmt.formatSourceChecked`.

A refusal means the file hit a self-hosted parser gap or a formatter bug
— **fix the underlying issue or leave the file unstaged; never
hand-format around a refusal**, and never reintroduce an ad-hoc
formatter (the F# bootstrap formatter that stripped `//` comments was
removed). Do not use any other formatter on `.l` files.

**Sandbox exception:** a session that cannot build `./bin/lyric` from
source (network-policy-blocked release download, no working F#
mint-fallback) has only the published NuGet `lyric` global tool available,
whose `lyric fmt` has been observed to diverge from `main`'s canonical
style for at least one file. `docs/03-decision-log.md` D-progress-543
documents the verified trigger, the interim hand-formatting substitute,
and the three conditions that must hold before it applies — read that
entry before skipping or hand-rolling formatting in this situation.

### Branches

The user assigns the working branch via the session prompt
(e.g., `claude/define-language-spec-5DbnS`). Develop, commit, and push
to that branch. Never push elsewhere without explicit permission.

### Autonomous-work default

When the user assigns a multi-stage task on a working branch, the
default is to **work through it without check-ins until you genuinely
need direction and have nothing else productive to do**.  Specifically:

- Plan the work (TodoWrite or equivalent), then execute. Do not pause
  between stages for "should I continue?" approvals.
- Commit and push regularly in coherent chunks; group related commits
  into a single PR when they belong together (e.g. one PR per
  milestone-stage), and open a fresh PR when the next chunk is
  scoped differently.
- **After opening a PR**, immediately call `subscribe_pr_activity` so
  that check-run completions, review comments, and CI events wake this
  session.  The subscription must cover the `claude-review` check: if
  it fails (REQUIRED findings), action the feedback and push fixes
  (potentially several times) until the check goes green.  See
  "Handling failed review checks" above for the full loop.
- If a stage hits a real blocker (missing decision, ambiguous spec,
  external dependency), park it with a clear note and move on to the
  next independent stage rather than stopping the session.
- Only stop and ask the user when **every** remaining task is
  blocked, or when an action falls The self-hosted compiler and runtime libraries make up the entire build chain:

- `lyric-stdlib/std/` — Lyric-language standard library source (`.l` files).
  The emitter resolves `import Std.X` by locating `lyric-stdlib/std/<x>.l` here,
  walking up from the binary's base directory or honoring `LYRIC_STD_PATH`.
  The `lyric-stdlib/std/_kernel/` subdirectory holds the audited extern boundary
  (see `docs/14-native-stdlib-plan.md` Decision F): only kernel files may
  contain `@externTarget` / `extern type` declarations or `import extern` statements.
  Key modules: `Std.Core` (Option, Result), `Std.Collections` (List, Map),
  `Std.String`, `Std.Char`, `Std.Json` (BCL-backed, `.NET`-only),
  `Std.Time` (Instant, Duration, now, nowEpochMillis, fromEpochMillis, toIsoString),
  `Std.Uuid` (newUuid, uuidToString, parseUuidOpt),
  `Std.Xml` (pure-Lyric XML 1.0 parser, cross-platform, D065),
  `Std.Yaml` (pure-Lyric YAML 1.2 + JSON parser, cross-platform, D065),
  `Std.JsonValue` (pure-Lyric strict RFC 8259 JSON value model with a
  parser and writer, dotnet and JVM, D145; native tracked in #7856),
  `Std.JsonRpc` / `Std.JsonRpc.Stdio` (JSON-RPC 2.0 peer with call
  deadlines and batches, plus NDJSON and Content-Length stdio framings,
  dotnet and JVM; formerly `lyric-jsonrpc`, D204),
  `Std.AnnotationMeta` (runtime reader for `config { }` field annotations
  embedded by the compiler: `fieldsWithAnnotation`, `allAnnotatedFields`;
  dotnet and JVM, native reports `Unsupported` until #8524; #7180, D225),
  `Std.Ed25519` (pure-Lyric Ed25519, D248), `Std.Zip` (pure-Lyric zip
  and DEFLATE, D248; `deflateRawSyncFlush`/`inflateRawUnterminated` for permessage-deflate payloads, D1507, and their `*With` forms with a sliding window, `slideWindow`, D1522), `Std.PluginSign` / `Std.PluginCatalogue` (plugin
  artifact signatures and per-application catalogues, docs/69 §12),
  `Std.BuildInfo` (the `BuildInfo` build-metadata record; the compiler
  synthesizes the per-build `buildInfo()` accessor into any file that imports
  it — docs/60 §9.2).
- `lyric-stdlib/tests/` — Lyric-language test suite for the stdlib. Each
  `*_tests.l` file is a standalone Lyric program that imports the modules
  it covers and asserts correctness via `Std.Testing`.
- The Lyric-compiled stdlib bundle (per `lyric-stdlib/lyric.toml`) ships
  as `Lyric.Stdlib.dll` directly — the SDK's `lib/Lyric.Stdlib.dll` is
  this bundle. `lib/Lyric.Stdlib.dll` is
  this bundle, not the retired F# shim.
- `lyric-compiler/msil/` — the self-hosted MSIL emitter (Phase 1, milestone
  M1.3, complete; the original F# `bootstrap/src/Lyric.Emitter/` is deleted).
  Lowers a parsed + type-checked Lyric source to a `dotnet exec`-runnable PE
  with a pure-Lyric PE/CLI-metadata writer.
- `lyric-compiler/lyric/` — the **self-hosted Lyric compiler** sources.
  M5.1 (lexer / parser / type checker / CST) and M5.2 stages 1–2
  (mode checker, contract elaborator) have shipped:
  - `lexer.l` — full self-hosted lexer: identifiers (NFC-normalised,
    UAX #31 XID_Start/Continue), keyword table, all integer/float
    literal forms, plain/interpolated/triple/raw strings, character
    literals (BMP `\u{…}`), punctuation, line and nested block
    comments, doc/module-doc comments, statement-end insertion, and
    diagnostics L0001–L0040 (PR #190, D-progress-093–D-progress-121).
  - `parser/` — self-hosted parser as a five-file `Lyric.Parser`
    library: `parser_ast.l` (the authoritative self-hosted AST type
    declarations, mirroring `Ast.fs`; the earlier standalone `ast.l` /
    `Lyric.Ast` mirror from PR #185 was a never-imported duplicate and
    was deleted), `parser_core.l`, `parser_exprs.l`,
    `parser_items.l`, `parser_cst.l` (PR #190, D-progress-128;
    CST layer added in D-progress-130).
  - `type_checker/` — self-hosted type checker `Lyric.TypeChecker`
    (PR #195, D-progress-132); nine files: `typechecker_checker.l`,
    `typechecker_constfold.l`, `typechecker_exprs.l`,
    `typechecker_resolver.l`, `typechecker_scope.l`,
    `typechecker_signature.l`, `typechecker_stmts.l`,
    `typechecker_symbols.l`, `typechecker_types.l`.
    **This is the type checker used for all user-code compilation** —
    `Msil.Bridge` (for `--target dotnet`) and `Jvm.Bridge` (for
    `--target jvm`) both `import Lyric.TypeChecker` and call
    `checkFile`.  Any T004x type error reported during `lyric build /
    lyric test` comes from    `typechecker_exprs.l` (or the other files
    in this directory).
  - `mode_checker/` — self-hosted mode checker `Lyric.ModeChecker`
    (PR #198, D-progress-133); two files: `modechecker_mode.l`,
    `modechecker_check.l`.  Enforces V0001–V0006 / V0009–V0011
    against the parsed AST.
  - `contract_elaborator/elaborator.l` — `Lyric.ContractElaborator`
    (M5.2 stage 2).  Walks each `IFunc` item and produces an AST
    where `requires:` / `ensures:` clauses are lowered into runtime
    `assert(...)` statements: requires asserts are prepended to the
    body block, and each top-level `SReturn` / trailing implicit
    fall-off is rewritten to bind the produced value into a synthetic
    `__lyric_result_<n>` local, run every ensures assert (with
    `EResult` substituted for the local), then yield / return the
    local.  The original `contracts` list on each `FunctionDecl` is
    preserved so the verifier and contract-meta consumers see the
    source-level clauses unchanged.  `@axiom` functions and
    body-less signatures are passed through untouched.  Nested
    returns inside `if` / `match` / loop bodies, protected-type
    entries, and loop `invariant:` lowering are deferred to a
    follow-up stage (the bootstrap emitter still inserts runtime
    checks for those via the exit-label routing in `Emitter.fs`).
  - `test_synth/test_synth.l` — `Lyric.TestSynth` library: source-text
    rewriter that backs `lyric test`.  Walks a `@test_module` file's
    AST, replaces each `ITest` with a synthesised `func __lyric_test_<i>`,
    and appends a synthesised `func main(): Int` that runs them and
    prints TAP-shaped output. This is fully self-hosted and handles `lyric test` completely.
  - `pipeline/pipeline.l` — `Lyric.Pipeline` shared target-independent
    middle-end driver (D-progress-647): diagnostics gating policy, the
    authoritative pass ordering (`pipeParseAndErase` /
    `pipeExpandAndRewrite` / `pipeCheckAndMono` / `pipeWeave`), and the
    deduped cross-package decl-collection families consumed by all three
    backend bridges (`Msil.Bridge`, `Jvm.Bridge`, `Lyric.LlvmBridge`).
    Depends only on front-/middle-end packages, never `Msil.*`/`Jvm.*`.
  - `mono.l` — `Lyric.Mono` monomorphizer (M5.2 stage 4, D-progress-229).
    Call-site monomorphizer for generic functions defined in the same
    compilation unit.  Collects all generic `IFunc` items, walks non-generic
    bodies to infer concrete type arguments (from literals and explicitly-
    annotated variables), produces specialised copies (e.g. `mapFoo__Int__String`),
    and rewrites call sites.  Public entry: `monoFile(file): MonoResult`.
  - `manifest.l` — `Lyric.Manifest` TOML parser for `lyric.toml`
    (M5.3 stage 1, D-progress-129).  Parses the subset of TOML used by the
    Lyric package system (`[package]`, `[project]`, `[dependencies]`,
    `[nuget]`, `[nuget.options]`, `[maven]`, `[maven.options]`,
    `[features]`, `[native]`).  The `[native]` table (N6.4,
    D-progress-564) supplies `triple` / `opt_level` / `extra_libs`
    defaults for `--target native` builds via `assembleNative`.
    `[maven]` parsing (D053 / `docs/31-maven-linking.md`;
    J5 M-6 parsing slice, #2668) mirrors `[nuget]`: `assembleMaven`
    yields a `MavenSection` of `MavenEntry` coordinate/version pairs
    plus `repositories` (default `["central"]`) and an optional
    `java_version`.  The Maven resolution/download path (M-7) is not
    yet wired.
  - `dotnet_target.l` — `Lyric.DotnetTarget`: the .NET version `--target dotnet`
    output is built for (`dotnetMajor`, `dotnetTfm`, `dotnetFrameworkVersion`,
    `runtimeConfigJson`). The one place the compiler names it; it must match
    the SDK pinned in `bootstrap/global.json`
    (`scripts/ci/check-dotnet-version.sh`).
  - `cfg.l` — `Lyric.Cfg` compile-time feature erasure (D045 /
    D-progress-299).  Self-hosted port of `bootstrap/src/Lyric.Emitter/Cfg.fs`.
    Provides `applyCfgErasure(active, declared, sf): CfgErasureResult`
    used by `Msil.Bridge.compileProjectToMsilWithFeatures` to drop
    `@cfg(feature = "X")`-annotated items whose feature is inactive.
    Emits `F0012` for malformed predicates and `F0013` for features
    absent from the manifest's `[features]` table (typo guard, opt-in
    via a non-empty declared set).  File-level `@cfg` annotations erase
    every item in the file.  Boolean composition (`any` / `all` /
    `not`) deferred to v1.1 per D045.
  - `fmt/` — self-hosted formatter `Lyric.Fmt` (M5.3 stages 2–5);
    three files: `fmt.l`, `fmt_core.l`, `fmt_items.l`.
  - `test_synth/test_synth.l` — `Lyric.TestSynth` rewriter (see above).
  - `cli/` — `Lyric.Cli` full command dispatcher (M5.3, D-progress-260);
    split into 13 files: `cli_shared.l` (helpers), `cli_build.l`,
    `cli_run.l`, `cli_fmt.l`, `cli_lint.l`, `cli_prove.l`, `cli_doc.l`,
    `cli_restore.l`, `cli_publish.l`, `cli_test.l`, `cli_bench.l`,
    `cli_openapi.l`, `cli_main.l` (dispatcher).  Handles all CLI commands:
    `build`, `run`, `fmt`, `lint`, `prove` (including `--json`,
    `--explain`, `--goal`), `doc`, `public-api-diff`, `restore`, `publish`,
    `repl`, `test`, `bench`, `openapi`, `lsp` (dispatched into
    `Lyric.Lsp.lspRunLoop`), and `--version`.  Also handles the internal
    flag `--internal-perpackage-build <entry.l> <outDir> [--target jvm]`
    (emit a driver's transitive `Std.*` import closure into per-package
    `Lyric.Stdlib.<X>.dll` assemblies; used by the self-hosted stdlib build
    pipeline, not user-facing).  This is the dispatcher the AOT entry point calls.
  - `repl/repl.l` — `Lyric.Repl` interactive REPL (D-progress-260).
    Script-accumulation loop; entry point `pub func runRepl(argv)`.
    `lyric repl` routes through this package.
  - `emitter.l` — `Lyric.Emitter` self-hosted emitter shim (D-progress-260).
    Shells out to `--internal-build` to compile Lyric source from within
    the self-hosted CLI.
  - `contract_meta.l` — `Lyric.ContractMeta` package (D-progress-260,
    D-progress-300 in-process JSON parser, D-progress-302 in-process
    resource readers).  Reads embedded `Lyric.Contract` metadata from
    compiled DLLs in-process via `Std.AssemblyResources` (no subprocess
    hop), parses to structured `Contract` / `ContractDecl`, and diffs
    public API surfaces for `public-api-diff`.
  - `contract_meta_emit.l` — `Lyric.ContractMetaEmit` package
    (D-progress-471 / docs/45).  Emits contract metadata version 3 with
    SHA-256 integrity hashing via a two-pass protocol: serializes with blank
    contractHash, computes SHA-256 of the blank JSON, then re-serializes with
    hash embedded.  Public entry point: `emitContractMetadata(contract): String`.
  - `contract_meta_emit_self_test.l` — `@test_module` covering the two-pass
    hashing protocol and JSON structure consistency (`testEmitSimpleContract`,
    `testHashConsistency`).  Runs in CI through
    `scripts/ci/compiler-self-tests-batch.sh` (`lyric test`, with
    `Lyric.ContractMetaEmit` named in the staged compiler bundle's driver,
    D450).
  - `restored_packages.l` — `Lyric.RestoredPackages` package
    (#1229 Phase A.3.2, D-progress-303).  Composes the contract-meta
    in-process readers into a single
    `loadRestoredPackage(dllPath): Result[List[RestoredArtifact], RestoredLoadError]`
    entry point for the self-hosted MSIL bridge's restored-dependency
    resolution path.  Mirrors
    `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::loadRestoredPackage`.
  - `verifier/` — `Lyric.Verifier` package (M5.3, D-progress-234).  Self-hosted
    port of the Phase 4 proof system: `vcir.l` (VC IR types), the `vcgen*.l` family
    (WP/SP calculus, loop invariant goals, Hoare call rule; split by walker in
    #8160: `vcgen.l` environment and sorts, `vcgen_expr.l` expression
    translation, `vcgen_calls.l`/`vcgen_callee.l` calls and contract unfolding,
    `vcgen_match.l`, `vcgen_wp.l`, `vcgen_sequence.l` evaluation order,
    `vcgen_loops.l`, `vcgen_effects.l`, `vcgen_arith.l` width obligations,
    `vcgen_goals.l`/`vcgen_file.l`/`vcgen_methods.l` goal entry points,
    `vcgen_contracts.l` cycles, `vcgen_monad.l` Result/Option), `smt.l`
    (SMT-LIB v2.6 renderer), `solver.l` (trivial syntactic discharger),
    `driver.l` (`prove(source): VerifySummary` entry point).  The
    driver invokes `Lyric.Weaver.weaveFile` before VC generation so
    proofs discharge against the woven body (D-progress-292 / #336).
  - `stubbable.l` — `Lyric.Stubbable` AST transform (D-progress-433): for each
    non-generic `@stubbable` interface, appends a synthesised `Stub` record +
    `impl` before type-check; entry point `stubbableRewriteFile(file): SourceFile`.
    For each supported method, the synthesised record adds a `_value` field (for
    non-Unit returns) and a `_counter: StubCounter = makeStubCounter()` field;
    the `impl` increments the counter on entry before returning the value.
    `import Std.Testing.Mocking` is injected automatically (deduplicated) whenever
    any stub is synthesised, so `StubCounter` / `makeStubCounter()` /
    `stubCounterIncrement` are always in scope without requiring the user to add
    the import.  Generic interfaces, `Self`-bearing and async methods are skipped.
  - `symbols/symbols.l` — `Lyric.Symbols` (D313): `SymbolId`, `DefPath` and the
    `DefPathInterner` shared by the resolver and the type checker (the checker
    re-exports it).
  - `tir/` — `Lyric.Tir` (docs/70 §6.2, D319): the typed IR data model. `Ty`
    (no error and no inference case; `tyEq` has no wildcard), `TExpr` and its
    kinds, `Callee`, `ConvKind`, typed patterns and the declaration records,
    over `SymbolId`s from `Lyric.Symbols`. `tir_self_test.l` covers it.
    `tir/verify/` is `Lyric.Tir.Verify` (D323): the I0003 verifier, run by
    passes through `Lyric.Pipeline.pipeVerifyTir`; `tir_verify_self_test.l`.
    `tir/build/` is `Lyric.Tir.Build` (D360): the checker's `Type` to `Ty` conversion
    and the I0002 census over `SymbolTable.exprTypes` (`LYRIC_VERIFY_IR=1`); the
    expression builder (`build_expr.l`, D366: `buildFnBody` and a builder census);
    `tir_build_self_test.l`.
  - `resolve/resolve_nodeids.l` — `renumberNodeIds` (docs/70 §6.1, D325): the
    dense per-file numbering of `Expr`/`Statement`/`Pattern` `nodeId`s, run after
    the last expansion (the parser leaves 0).
  - `resolve/` — `Lyric.Resolve` (docs/70 §4.3-§4.4, D313): the declaration
    table with a DefPath for every declaration kind (`resolve_collect.l`), a
    file's import scope (`resolve_scope.l`), the §4.3 lookup `resolveBare` /
    `resolvePath` (`resolve_lookup.l`) and `buildResolverContext`
    (`resolve_driver.l`).  `resolve_self_test.l` covers it.  The checker takes every bare-name
    answer for the checked package from it (D314-D318); only a dependency's
    signature scope still uses the checker's own scan.
  - `weaver/weaver.l` — `Lyric.Weaver` package (D-progress-292).
    Self-hosted port of `bootstrap/src/Lyric.Emitter/Weaver.fs`.
    Replaces each aspect-matched IFunc with a renamed
    `__aspect_target` plus a wrapper carrying the composed
    (aspect ++ target) contracts; called from the verifier driver
    so `lyric prove` sees the woven body (#336).
  - `lexer_self_test.l`, `parser_self_test.l`,
    `typechecker_self_test.l`, `modechecker_self_test.l`,
    `contract_elaborator_self_test.l`, `cfg_self_test.l`,
    `derives_self_test.l`, `mono_self_test.l`, `fmt_self_test.l`,
    `result_generic_specialization_self_test.l`, `stubbable_self_test.l` —
    `@test_module` self-tests run in CI via native `lyric test`
    (linking the compiler DLLs as restored deps, #2364 / D-progress-456);
    their former F# `SelfHosted*Tests.fs` wrappers were deleted.
  - `test_synth_self_test.l`, `manifest_self_test.l`,
    `contract_meta_self_test.l`, `restored_packages_self_test.l`,
    `verifier_self_test.l`, `generator/generator_self_test.l` —
    `func main` self-test consumers, run by `make test-emitter`
    (`lyric test --target dotnet`); their migration to `@test_module` form is
    deferred (each surfaces a real self-hosted gap, tracked in #2580).
  - `weaver_self_test.l` — `@test_module` covering the todo/06
    weaver features (config wiring #683, call context #682,
    `@inline_template` #681), regression cases for the
    duplicate-key crash (#1296) and duplicate-diagnostic
    emission (#1299), B′-mode/row-clause coverage (D114/D115),
    and aspect-contract `args.<field>` rewrite + elaboration
    coverage (D118).  **Runs in CI** via native `lyric test`
    (the dedicated "Weaver self-test" step in
    `.github/workflows/ci.yml`), resolving its `Lyric.*`
    imports by linking the stage-1 bundle DLLs as restored
    deps (#2364; the former "not wired into CI, tracked in
    #1324" state is resolved).
  - `weaver_ci_test.l` — regular `func main(): Int` companion program
    (not `@test_module`) that exercises the same three todo/06 weaver
    features: config-block prelude injection (A0044 on missing default),
    call-context short-name injection (A0043 on unknown field), and
    `@inline_template` argument rewriting (A0042 on arity mismatch).
    Written as a plain program so it can be compiled and run without `Lyric.TestSynth` rewriting.
    **Not yet wired into CI** — pending the `lyric test` infrastructure
    in #1324 that would let the CI runner resolve `Lyric.Weaver` imports.
    Manual-run instructions are in the file's header.
  - `bitwise_self_test.l` — `@test_module` and the first executable
    regression test for a self-hosted-only *language feature*: the
    bitwise integer methods `.and/.or/.xor/.shl/.shr` (#1610).  Run in
    CI via native `lyric test` (issue #1611) on **both targets**:
    `--target dotnet` compiles it in-process through the self-hosted
    `Msil.Bridge`; `--target jvm` compiles it in-process through the
    self-hosted `Jvm.Bridge` (`compileToJarBundled` bundles the user
    package plus its transitive stdlib-import closure into one runnable
    JAR) and runs it under `java`.  Both assert every runtime value.
    Imports only `Std.*`, so no `LYRIC_LOAD_COMPILER=1` is needed. The JVM path required a round of
    JVM-backend hardening (expression-position if/match/try, union
    field binding, i64 literals, comparison materialization, basic-block
    stackmap frames, String predicate methods).
  - `aspect_weave_self_test.l` — `@test_module` end-to-end regression test
    for aspect weaving (#3402).  Runs real woven functions and asserts
    runtime values: out-variable `ret = proceed()` advice (the headline
    #3402 form that produced `InvalidProgramException` before the weaver
    lowered the `around(...) -> ret` binding), the `call.proceed()` library-
    template spelling, short-circuit advice (target not run), a
    `call.shortName`-gated proceed, expression-style advice, and a
    `Unit`-returning woven function.  Run in CI via native `lyric test` on
    **both targets** (like `bitwise_self_test.l`): `--target dotnet` through
    `Msil.Bridge`, `--target jvm` through `Jvm.Bridge` `compileToJarBundled`.
    Imports only `Std.*` (no `LYRIC_LOAD_COMPILER=1`).
    Cross-package `from`-instance library aspects are now supported by the
    weaver (D-progress-525, #3414); `aspect_weave_self_test.l` does not yet
    exercise the multi-file scenario where a consumer package imports a
    library template — a runtime test is tracked separately (#3498).
  - `async_spawn_self_test.l` — `@test_module` runtime regression test for the
    structured-concurrency keywords `scope { }` / `spawn e` / `await t` (D119
    slice S4 / D120, D-progress-602).  Runs real concurrent work and asserts
    runtime values: two spawns joined by early `return` inside a scope, the same
    by fall-off, a bare no-scope spawn, three concurrent spawns, a
    `Unit`-returning spawn, a spawn-binding name reused across sibling scopes, a
    reference-typed (`String`) result, and a panicking spawned task whose failure
    propagates through `await`.  Run in CI via native `lyric test` on **both targets**
    (like `bitwise_self_test.l`): `--target jvm` is the load-bearing run
    (real virtual-thread `ExecutorService` codegen — `scope` open/close,
    `spawn` → `Callable` submit → `Future`, `await` → `__lyric_await` join),
    `--target dotnet` exercises the degenerate-synchronous MSIL path plus the
    async-SM spawn-in-scope pre-scan fix.  Test blocks `await` the async helpers
    so the value resolves on both the synchronous JVM path and the blocking-
    `GetAwaiter().GetResult()` MSIL path (as `async_sm_self_test.l` does).
    Imports only `Std.*`.  A tenth case (`reassignedSpawnHandle`, #5205) covers a
    `var` spawn handle reassigned to a second spawn and awaited again — the JVM
    `SAssign` `recordSpawnResultType` wiring and the MSIL `LBVar`/`SAssign` await
    pre-scan collection both exercise it.
  - `block_shadow_self_test.l` — `@test_module` runtime regression test for
    general nested-block variable shadowing on both backends (#5191,
    D-progress-603).  Before the fix, a nested `{ }` block that re-bound a name
    still live in an enclosing scope reused the enclosing slot and never restored
    the name→slot mapping on block exit, so the outer binding read the inner
    (shadow) value (`val t = 7; if c { val t = 99 }; t` returned `99`, not `7`);
    spawn-independent and identical on MSIL and JVM.  10 cases (`if`-then/`else`,
    nested doubles, loop-body shadow, `var` mutation through a nested block,
    `match`-arm shadow, value-producing block shadow, reference-typed shadow,
    sibling scopes, and a `scope { }`-body shadow, #5204).  Run in CI via native
    `lyric test` on **both targets** (like `bitwise_self_test.l`).  Imports only
    `Std.*`.
  - `auto_ffi_self_test.l` — `@test_module` covering self-hosted
    metadata-based auto-FFI resolution (epic #1622, Phase 3c): the MSIL
    emitter resolves `ExternTypeName.method(args)` calls from real .NET
    reference-assembly metadata (`Msil.MetadataReader`) at compile time
    and emits the real MemberRef instead of the legacy guess.  Run in CI
    via native `lyric test` (compiles `extern type Math = "System.Math"` /
    `Math.Max(2,5)` through the self-hosted `Msil.Bridge`, whose codegen
    reads the reference pack at compile time, then asserts the runtime
    values).  Imports only `Std.*`.
  - `auto_ffi_jvm_self_test.l` — `@test_module` covering the JVM analog of
    epic #1622: the self-hosted JVM emitter resolves
    `extern type T = "java.lang.Math"` / `T.method(args)` calls from real JDK
    metadata at compile time and emits the real
    `invokestatic owner.name(desc)` (static), `invokevirtual` (instance), or
    `new + invokespecial <init>` (constructor via `T.new(args)`) instead of the
    legacy `([Object…])Object` guess.  Also covers Maven/non-JDK JAR resolution
    via `LYRIC_FFI_JARS`.  The resolver (`lyric-compiler/jvm/auto_ffi.l`
    + `class_reader.l`, over `Std.Zip`'s `readPrefixedZipDirectory`) is a pure-Lyric stack
    that reads the `.class` entry straight out of `java.base.jmod` (a ZIP of
    DEFLATE-compressed class files behind a 4-byte JMOD magic header),
    enumerating entries via the ZIP **central directory** (JMOD entries use
    streaming data descriptors, so local-header sizes are zero) and scoring
    overloads in `Jvm.AutoFfi.findBestMethod` / `findBestConstructor`.  Run in
    CI via native `lyric test --target jvm` (compiles the module in-process
    through the self-hosted `Jvm.Bridge` `compileToJarBundled` and runs it
    under `java`).  Imports only `Std.*`.
  `Lyric` is registered as a built-in head in `Emitter.fs:isBuiltinHead`,
  so `import Lyric.<X>` resolves under this directory.  The
  `Lyric.<X>` namespace is reserved for the self-hosted compiler
  tree alone; do not add unrelated packages here.
  Phase 5 §M5.1 stage 5' (D-progress-130) layers a red/green CST on
  top of the self-hosted lexer + parser: `SpannedToken.leadingTrivia`
  preserves whitespace, newlines, and non-doc comments; the parser
  builds a `GreenNode` tree alongside the AST at the
  file/import/item/annotation granularity and exposes it as
  `ParseResult.cst` (with `ParseResult.source` for byte-faithful
  reconstruction via `nodeSourceText`).  CST types and the
  event-based builder live in
  `lyric-compiler/lyric/parser/parser_cst.l`.
- `bootstrap/src/Lyric.Cli.Aot/` — the only remaining project under
  `bootstrap/`.  Every user command (`lyric build`, `lyric run`, `lyric fmt`,
  `lyric publish`, `lyric restore`, `lyric prove`, `lyric doc`, `lyric lint`,
  `lyric test`, `lyric bench`, `lyric openapi`, …) flows through this AOT
  entry point, whose `Program.cs` is a pure trampoline into the Lyric-emitted
  `Lyric.Cli.Program.main` (in `Lyric.Lyric.Cli.dll`, produced by
  `bootstrap.sh -stage 1`).  There is no F# anywhere in the repository: the
  old `bootstrap/src/Lyric.Cli/`, `bootstrap/src/Lyric.Emitter/` and
  `bootstrap/tests/` projects, the `SelfHosted*Bridge.fs` shims and
  `Manifest.fs` were deleted (the manifest parser is `lyric-compiler/lyric/manifest.l`).

### Other top-level directories

These directories exist at the repo root alongside `bootstrap/`, `lyric/`,
`lyric-stdlib/`, `book/`, and `docs/`:

- `lyric-cache/` — `lyric-cache` library: typed key-value cache with TTL
  behind a `CacheStore` interface (`Lyric.Cache`). The in-process store is the
  one in-tree backend and is a thread-safe protected type (#7457); `FunctionCache` and
  `ItemCache` aspect templates. Redis and memcached are `Lyric.Cache.Redis` and
  `Lyric.Cache.Memcached` in `lyric-ecosystem` (D056, D552).
- `lyric-db/` — `lyric-db` library: typed SQL query helpers over
  `System.Data` (`Db.Kernel.Net`, Npgsql and Microsoft.Data.Sqlite) on
  `dotnet` and JDBC (`Db.Kernel.Jvm`, org.postgresql and org.xerial
  sqlite-jdbc) on `jvm`, selected by the exclusive `dotnet`/`jvm` features
  (D-progress-225 / D056, #8932). `targets = ["dotnet", "jvm"]`: no native
  driver, so a native build fails with `F0054`/`F0055` (D603).
- `lyric-health/` — `lyric-health` library: health-check endpoint
  and liveness/readiness probe helpers (D-progress-225 / D056).
- `lyric-logging/` — `lyric-logging` library: structured logging
  adapters (`Lyric.Logging`) backed by `Std.Log` (D-progress-222 / D054).
- `lyric-otel/` — `lyric-otel` library: OpenTelemetry span and metric
  recording (D-progress-221 / D055) plus an OTLP/HTTP protobuf exporter
  (`OTel.Otlp`, pure-Lyric codec over `lyric-proto`, D069), real on both
  targets (`HttpClient` on dotnet, `java.net.http` on jvm; the JVM transport is
  tested against an in-process collector in `jvm-ecosystem-suites.sh`).
  Traces and metrics only: there is no OTLP logs exporter and no OTLP/gRPC
  transport (D552 item 2).
- `lyric-proto/` — `lyric-proto` library: pure-Lyric Protocol Buffer (proto3)
  wire-format encoder and decoder (D067).  Kernel helpers: ProtoBuffer
  (MemoryStream accumulator) + IEEE 754 bit extraction (BitConverter).  Used
  by lyric-grpc for payload framing and available directly for manual OTLP or
  other protobuf message construction.
- `lyric-grpc/` — `lyric-grpc` library: general-purpose gRPC client and server (D068, D281, D802, D804, D806; D1509: the client and the server build on `--target native`, a handler panic recovered by `runGuarded`).
  Pure Lyric on every target with no SDK behind it: no `[nuget]`, `[maven]` or
  `[features]` (D806, docs/72 slice 10). The client is `Grpc.Client` over
  `Std.HttpEngine.H2Client` (`Grpc.Wire` for the wire format, docs/72 slice 6).
  Unary and server-streaming
  calls, metadata, deadlines, `GrpcStatus` mapping and `checkRateLimit` (the
  `Lyric.Resilience` token bucket on both targets);
  accepts and returns raw `slice[Byte]` payloads, so compose with lyric-proto
  for protobuf encoding. Server hosting (`addUnary`/`addServerStreaming`,
  `start`/`startTls`/`startHandle`/`startHandleAt`/`startHandleTlsAt`/`stop`) is
  one pure-Lyric server on both targets (`Grpc.Server` over `Std.HttpEngine.H2Conn`,
  docs/72 slice 8, D804): h2c and
  TLS (ALPN `h2`), gzip request decode with a bounded output, `grpc-timeout`
  enforcement (`DeadlineExceeded`, `Grpc.requestTimeoutMs`, a watcher that waits on a semaphore, not a poll) and handler panic
  isolation (D287's compression, deadline and TLS limits lifted). Client-streaming and bidirectional calls (docs/72 slice 9, D805) are one handle on the client (`openCall`, `sendMessage`, `halfClose`, `receiveMessage`, `finishClientStream`, `cancelCall`, `closeCall`, `callClientStreaming`) and `addClientStreaming`/`addBidiStreaming` handlers (`next()`, `emit`) on the server, window-bounded both ways. `Grpc.Net.Client`
  and grpc-java survive only as the independent peers of the separate
  `lyric-grpc/interop/` project (own manifest with `[nuget]` and `[maven]`; run by
  `scripts/ci/grpc-interop.sh` and the `grpc-interop` JVM suite).
- `lyric-web/` — `lyric-web` library: HTTP server framework
  (`Lyric.Web`) built on `Std.HttpServer` (D-progress-223 / D057). One
  server on dotnet, the JVM and native (docs/73 S6, D791): `Web.serve`,
  `serveStreaming` and `serveTls` are one accept loop over the shared
  driver (`tryNextContext`); `Web.Kernel.Runtime` holds only the rate
  limiter, background workers, request tasks, crash isolation and the
  WebSocket hand-over, and lyric-web has no `[maven]` table.
- `lyric-mq/` — `lyric-mq` library: transport-agnostic message queue
  (`Lyric.Mq`). The reference backend is the in-process broker
  (`Mq.InMemory`: protected types, pure Lyric, identical on dotnet and the
  JVM; it also passes its conformance suite on native), reachable through
  `connect()`/`connectTo()`. Networked brokers are not part of the package
  (D552): `Lyric.Mq.ActiveMq`, `Lyric.Mq.RabbitMq` and `Lyric.Mq.Sqs` in
  `lyric-ecosystem` implement `MessageQueue`/`QueueConsumer` and run
  `Testing.Conformance.Mq` from `lyric-conformance`; see `lyric-mq/README.md`.
  `MessageQueue`/`QueueConsumer`/`DeadLetterStore` interfaces; `Idempotent`
  and `DeadLetter` aspect templates.
- `lyric-jobs/` — `lyric-jobs` library: background job scheduling
  (`Lyric.Jobs`). **`InProcessJobScheduler` is the one backend and is real
  on dotnet and the JVM and works on native (D604); the Hangfire, Quartz.NET
  and JVM Quartz backends (`Jobs.connect*`, `NativeJobScheduler`) were removed
  from the API (D552) and are `Lyric.Jobs.Hangfire`, `Lyric.Jobs.QuartzNet`
  and `Lyric.Jobs.Quartz` in `lyric-ecosystem`, see `lyric-jobs/README.md`**; `JobHandler`/`JobScheduler` interfaces;
  `InProcessJobScheduler` for tests; `Retryable` and `Timed` aspects.
- `lyric-mail/` — `lyric-mail` library: email sending (`Lyric.Mail`).
  SMTP via `System.Net.Mail` on `dotnet` and Jakarta Mail on `jvm`
  (**implemented on both targets, #7462**; `targets = ["dotnet", "jvm"]`, no
  native build, D603); Amazon SES (v2, SigV4) and SendGrid (v3) are
  pure-Lyric HTTPS clients over `Std.Http` on both targets; typed
  `EmailMessage`/`EmailAddress`/`Attachment`; `sendSimple`/`sendHtml`
  helpers.
- `lyric-storage/` — `lyric-storage` library: object storage
  (`Lyric.Storage`). Local filesystem is the only backend and is real on
  dotnet, the JVM and native (`Storage.Port`: the managed kernels behind
  `Result`s, a standard-library implementation on native; D604); the unimplemented S3 and Azure Blob
  factories were removed (D552, migration note in
  `lyric-storage/README.md`); S3, Azure Blob and GCS are `Lyric.Storage.S3`,
  `Lyric.Storage.AzureBlob` and `Lyric.Storage.Gcs` in `lyric-ecosystem`; `StorageBucket` interface with
  put/get/delete/list/presignedUrl/exists; `AuditAccess` and
  `ValidateKey` aspects.
- `lyric-auth/` — `lyric-auth` library: transport-agnostic authentication
  (`Auth`). JWT verification (`verifyJwt`) with algorithm pinning (RFC 8725
  §3.1; prevents alg=none forgery and HS256/RS256 confusion); claim extraction
  (`extractClaim`); constant-time API key comparison (`verifyApiKey`); role
  allow-list helper (`rolesContain`). `.NET` and JVM backends via
  `Auth.Kernel.Net` / `Auth.Kernel.Jvm`.
- `lyric-resilience/` — `lyric-resilience` library: retry and circuit-breaker
  aspect templates (`Lyric.Resilience`). `Retry` aspect template with
  configurable `maxAttempts`, `initialDelayMs`, `maxDelayMs` (cap), and
  `jitterFraction` (uniform jitter, default 10 %); `CircuitBreaker` aspect
  template with `failureThreshold` and `cooldownMs`; `backoffDelay` helper.
  Applies to functions returning `Result[T, String]`.
- `lyric-validation/` — `lyric-validation` library: declarative input
  validation (`Lyric.Validation`). String and numeric combinators;
  `combine`/`all`/`toResult` helpers; `ValidateInput` and `ValidateEmail`
  aspects. Distinct from contract `requires:` — produces user-facing
  error messages.
- `lyric-ws/` — `lyric-ws` library: WebSocket server (`Lyric.Ws`).
  `Ws.startServer` is pure-Lyric RFC 6455 over `Std.TcpHost`
  (`Ws.Kernel.Net`) on dotnet, the JVM and native (D787); `Web.addWebSocket`
  is served through `takeConnection` on every target since D791, and
  `lyric-ws` has no JVM-specific kernel or Maven dependency (D796); each connection has a bounded outbound queue (`send` and `broadcast`
  return once a frame is queued; a slow consumer is dropped with 1008),
  write, idle and handshake timeouts and a connection cap, all
  `WsServerOptions` fields (D792, D793), and `Ws.startServerTls` serves wss
  (D794); `WsHandler`/`WsRegistry` interfaces; `WsAuth` and
  `WsRateLimit` aspects.
- `lyric-session/` — `lyric-session` library: session management
  (`Lyric.Session`). `SessionStore` interface and the in-process store,
  pure Lyric on dotnet, the JVM and native; session config (TTL, cookie
  name, SameSite, Secure, HttpOnly). The Redis backend (`connectRedis()`,
  StackExchange.Redis and Lettuce kernels) was removed (D614): use
  `Lyric.Session.Redis` (`session-redis`) in lyric-ecosystem.
- `lyric-search/` — `lyric-search` library: search engine integration
  (`Lyric.Search`). Elasticsearch and Meilisearch backends, implemented
  over plain HTTP and JSON on `Std.Http`/`Std.Json` (#5408), no native SDK —
  **tested on both targets against a fake `Std.HttpServer` engine
  (`tests/search_live_tests.l`), but neither backend has been driven against
  a real cluster in CI (the `bodyText` defect of #8940 does not reproduce), and
  the `SearchClient` conformance suite runs against both over HTTP against
  stateful fakes (`lyric-search/conformance/`), see `lyric-search/README.md`**;
  `SearchClient` interface with index/search/suggest/delete/createIndex.
- `lyric-feature-flags/` — `lyric-feature-flags` library: runtime feature
  toggles (`Lyric.Flags`). Only an in-process `FlagStore` (`InProcessFlagStore`)
  ships — **there is no remote (HTTP-polling) store**; a prior revision
  declared one (`Flags.connectRemote()`/`NativeFlagStore`) via `extern
  package`, which never resolves to a real binding on either backend
  (issue #5324) and was removed, see `lyric-feature-flags/README.md`.
  `FlagGated`/`FlagVariant` aspects; `getBool`/`getString`/`getInt` typed
  accessors.
- `lyric-i18n/` — `lyric-i18n` library: internationalization (`Lyric.I18n`).
  `TranslationStore` interface; `{placeholder}` variable substitution;
  locale fallback chain; JSON-based translation loading; BCP 47 locale
  parsing.
- `lyric-testing/` — `lyric-testing` library: test helpers and mocks
  (`Lyric.Testing`, `targets = ["dotnet", "jvm"]`). `MockMailSender`, `MockStorageBucket`,
  `MockMessageQueue`, `MockQueueConsumer`, `MockSessionStore`, `MockFlagStore`,
  `MockCacheStore`, `MockDbConnection`, `MockJobScheduler`, `MockSearchClient`,
  `MockTranslationStore`, `TestClock`; `Testing.Ws` (`MockWsRegistry`,
  `MockWsHandler` and the `connect`/`receive`/`disconnect` drivers, a separate
  package so `import Testing` does not pull `lyric-ws`); `Testing.Conformance.Db`
  (the `DbConnection`/`DbTransaction` suites, here because `lyric-db` has no
  native build); `TestContext` factory; `assertOk`/`assertErr`/`assertSome`/`assertEq`/
  `assertTrue`/`assertFalse` assertion helpers.
- `lyric-conformance/` — `lyric-conformance` library (`Lyric.Conformance`):
  the conformance suites `Testing.Conformance` and `Testing.Conformance.Cache` /
  `.Flags` / `.Session` / `.Mq` / `.Storage` / `.Jobs` / `.Search`, split out of
  `lyric-testing` so they depend only on the interface packages and build for
  dotnet, the JVM and native (D604), with `Testing.Conformance.I18n` among them.
  `tests/conformance_tests.l` runs each suite against its in-tree backend on every
  target; the search suite runs against `MockSearchClient` (in `lyric-testing`)
  and against the Elasticsearch and Meilisearch backends over HTTP in
  `lyric-search/conformance/` (stateful fakes, `scripts/ci/search-conformance.sh`).
- **Moved out of this repository.** `lyric-lambda`, `lyric-aws-secrets` and
  `lyric-aws-xray` live in `nichobbs/lyric-ecosystem` as `Lyric.Lambda`,
  `Lyric.AwsSecrets` and `Lyric.AwsXRay` (D620, docs/35 keeps the design);
  `@secretsManager`/`@parameterStore` still work through `Std.AnnotationMeta`
  (D225). The Redis session backend is `Lyric.Session.Redis` there (D614).
  Every other SDK-bound backend is a package of that repository too (docs/71,
  D552, D561); do not add one here.
- `lyric-gpu/` — `lyric-gpu` library: WebGPU compute and offscreen rendering for `--target native` over wgpu-native (`Gpu`; `Gpu.Kernel.Wgpu` is `lyric bindgen` output, never hand-edited). Examples `compute`, `triangle` and `quad` (golden images) run in CI on lavapipe via `scripts/ci/gpu-examples-e2e.sh`, and `window` (an SDL3 window with a wgpu surface, screenshot-checked under Xvfb) via `scripts/ci/gpu-window-e2e.sh` (D194, D196, D197, docs/67 G5).
- `lyric-window/` — `lyric-window` library: SDL3 windows, input events, clipboard, timing and audio for `--target native` (`Window`; `Window.Kernel.Sdl` is `lyric bindgen` output, never hand-edited). SDL3 via pkg-config; CI builds the pinned release tarball (`scripts/ci/build-sdl3.sh`) and runs the headless demo (`scripts/ci/window-examples-e2e.sh`) (D195, docs/67 G4).
- `lyric-gpu-window/` — `lyric-gpu-window` library: `GpuWindow.surfaceFor`, the one bridge from a `lyric-window` window to a `lyric-gpu` surface (X11, Wayland, Win32, and macOS through the window's `CAMetalLayer`; D317).
- `lyric-unicode/` — `lyric-unicode` library: the Unicode 16.0 properties (`Unicode.Data`), the Unicode Bidirectional Algorithm (`Unicode.Bidi`, UAX #9), line breaking (`Unicode.LineBreak`, UAX #14) and word boundaries with editor word movement (`Unicode.WordBreak`, UAX #29, D412) in plain Lyric over code points, on every target; Unicode's `BidiCharacterTest.txt`, `LineBreakTest.txt` and `WordBreakTest.txt` are vendored and pinned in `tests/conformance/` and pass on dotnet, the JVM and native (D371, D411). The tables are written by `tools/generate` (a Lyric program) from the UCD files pinned in `ucd/`; never edit them by hand (D373). `lyric-text` and the native `lyric-ui` core build on it (D372).
- `lyric-unicode-dict/` — `lyric-unicode-dict` library: dictionary word segmentation for Thai, Lao, Khmer and Myanmar (`Unicode.Dictionary`, D414), opt-in because its word lists are 1.6 MB: ICU 74.2's dictionary break engines ported to plain Lyric over ICU's own word lists (`Unicode.Dictionary.Data`, written by `tools/generate` from the dictionaries pinned in `dict/`; never edit it by hand), with `lineBreaksIn`/`wordBoundariesIn` adding the dictionary's breaks to `lyric-unicode`'s. `tests/conformance/DictionaryBreakTest.txt` holds ICU 74.2's own answers for 4000 lines, recorded by `tools/reference` (a native program calling ICU), and passes on dotnet, the JVM and native. Wiring it into `lyric-text` and the native `lyric-ui` host is #8832.
- `lyric-text/` — `lyric-text` library: font loading, HarfBuzz shaping, FreeType rasterising, a glyph atlas, fallback chains and line layout (UAX #14 breaks and UAX #9 reordering from `lyric-unicode`, D372) for `--target native` (`Text`; `Text.Kernel.Freetype` and `Text.Kernel.Harfbuzz` are `lyric bindgen` output, never hand-edited). FreeType and HarfBuzz via pkg-config; the `shape` example (with a golden scene) runs in CI via `scripts/ci/text-examples-e2e.sh` (D199, docs/67 G6).
- `lyric-draw/` — `lyric-draw` library: an immediate-mode 2D renderer on `lyric-gpu` and `lyric-text` for `--target native` (`Draw`: rectangles, rounded rectangles, borders, shadows, images, clips, text). The `scene` example (golden image and a text-heavy frame budget) runs in CI on lavapipe via `scripts/ci/draw-examples-e2e.sh` (D200, docs/67 G6).
- `lyric-game/` — `lyric-game` library: the deterministic core of 2D games (`Game.Clock` fixed timestep, `Game.Rng`, `Game.Input` frames, `Game.Replay` recordings, `Game.Inflate`/`Game.Image` PNG, `Game.Audio` WAV and mixer, `Game.Sprites`), buildable on every target, and `platform/` (`Game.Run`, native only: window, GPU and audio loop, headless `renderRecording`). The Breakout sample (`examples/breakout`) has a pure rules package tested with a checked-in recording and a native app; `scripts/ci/game-examples-e2e.sh` replays it headless and in an Xvfb window (D201, docs/67 G7).
- `lyric-ui/native/` — the native `lyric-ui` host (D203, D268, docs/67 G10): `Lyric.Ui.Native.Core` (`Ui.Native.Theme`/`Client`/`Wrap`/`Layout`/`Interact`/`Access`, host-free, tests on every target; `Wrap` is the soft-wrapped text of text areas and the one line of single-line inputs, D268, D413, with UAX #14 breaking and UAX #9 bidirectional reordering, visual carets with affinity, and UAX #29 word movement from `lyric-unicode`'s `Unicode.LineBreak`, `Unicode.Bidi` and `Unicode.WordBreak`, D216, D372, D413; `Access` is the accessibility tree, roles, diffs and assistive-technology requests, D214, published through AccessKit by `lyric-access`, D376) and `host/` (`Ui.Native.Paint`, `Ui.Native.Run`: window loop and headless harness, `--target native`). `Ui.Native.Run.run(cfg, route)` takes the same `route` as the web and desktop hosts; `host/examples/customers` runs `examples/ui-customers` unchanged, and `scripts/ci/ui-native-e2e.sh` checks it against golden frames (including a Hebrew and Arabic text area) and in an Xvfb window.
- `lyric-access/` — `lyric-access` library: accessibility for the native `lyric-ui` host through AccessKit (D376, docs/67 G10). `Access.Plan` (host-free, every target: node numbers, text runs, selections) and `platform/` (`--target native`: `Access.Kernel.Accesskit`, `lyric bindgen` output from accesskit-c 0.23.2, one file per OS, never hand-edited; `Access.Platform`, the AT-SPI, NSAccessibility and UI Automation adapters). Checked over AT-SPI by `scripts/ci/ui-native-e2e.sh` and through UI Automation by `scripts/ci/access-platform-e2e.sh`.
- `lyric-forms/` — `lyric-forms` library (`experimental`): pure,
  UI-independent form drafts, validation and field paths for `lyric-ui`
  (docs/65 §11, D137).
- `lyric-ui/` — `lyric-ui` library (`experimental`): the model-view-update UI
  core, session driver and server-driven web and desktop hosts (docs/65, D137,
  D139); its native host is `lyric-ui/native/` (above).
- `lyric-mcp/` — `lyric-mcp` library (`experimental`): Model Context Protocol
  client and server over `Std.JsonRpc`, revision `2026-07-28` (docs/62, docs/64).
- `lyric-docker/` — `lyric-docker` library (`experimental`): Docker Engine API
  client over Unix-socket `Std.Http` (docs/54).
- `lyric-generator-sdk/` — `lyric-generator-sdk` library (`stable`): the API
  package of the `SourceGenerator` plugin point (docs/40, docs/69, D207).
- `lyric-vscode/` — VS Code extension (LSP client) for the Lyric language
  server (`docs/16-lsp-vscode-plan.md`).
- `resolver/` — Java-side Maven resolver JAR that the self-hosted
  `lyric restore` (`lyric-compiler/lyric/cli/cli_restore.l`) shells out to for
  `--target jvm` dependency resolution (D053); `make maven-resolver` builds it.
- `scripts/` — build and release automation, including
  `scripts/bootstrap.sh` which implements the three-stage reproducibility
  bootstrap (F# → self-hosted → self-hosted² binary comparison).
- `examples/` — standalone Lyric example programs referenced from the
  book and README.
- `docs/native-plan/` — complete implementation plan for the LLVM native backend:
    `README.md` (overview), `01-design-decisions.md` (D-N-001–D-N-013),
    `02-architecture.md` (IR types, pipeline, Hello World example),
    `03-type-mapping.md` (Lyric → LLVM IR type map),
    `04-arc-design.md` (ARC runtime, lyric_rt.h),
    `05-ffi-design.md` (extern func, NativePtr, _kernel_native/),
    `06-async-design.md` (LLVM coro.*, Phase 2 async),
    `07-stdlib-port.md` (@cfg(target=...) conditional imports),
    `08-work-items.md` (48 base work items N0–N7, plus N8 async and N9 HTTP/TLS).
    All 13 decisions are mirrored in `docs/03-decision-log.md` (D-N-001–D-N-013).
    **Agents implementing the native backend must read this directory before starting.**
    Phase 1's first slice (N0, N1, N4.1/N4.6, and the console/math/libc +
    bridge/CLI subsets) **shipped** in D-progress-540 with three plan
    corrections codified in D-N-014: the backend lives at
    `lyric-compiler/lyric/llvm_*.l` as `Lyric.Llvm*` packages (a new `Llvm`
    package head is unbootstrappable — every stage-0 seed must already
    resolve the head, and only `Lyric`/`Msil`/`Jvm`/`Std` qualify), native
    kernel selection is loader-based (`_kernel_native/<basename>` preferred
    over `_kernel/<basename>`, same package name — the `_kernel_jvm/`
    model) rather than `@cfg`-gated imports, and the entry points are
    `codegenNativePackage`/`codegenNativeBundle`/`lowerNativePackage`
    (bare-name collision with the MSIL/JVM entry points in the
    restored-bundle resolver).  Read D-N-014 and D-progress-540 alongside
    the plan.  Phase N2 is **complete**: its core (records, unions, enums,
    distinct types, pattern matching, ARC insertion per `04-arc-design.md`
    Rules 1–7) shipped in D-progress-545, closures (N2.6) in
    D-progress-548, and `NativeWeak[T]` (N2.5) in D-progress-549 — all
    verified by `llvm_heap_self_test.l`, whose ARC cases compile with
    `-fsanitize=address` so leaks / use-after-free / double-release fail
    the run.  Generic monomorphization (N3.1, D-progress-546/547) and
    tuples (N3.3, D-progress-550) also ship; interfaces (N3.2,
    D-progress-568, ASan-verified) and protected types (N3.4,
    D-progress-573, D-N-017) now shipped — N3 is complete (`when:`/
    invariant barriers and generic protected types deferred, tracked in
    D-N-017).  Phase N4 is complete
    (D-progress-551/552): the N0100 mode-checker FFI boundary
    (`NativePtr[T]`/`nativeAddrOf`/`nativeNullPtr` only in `@unsafe_ffi`
    functions and `_kernel_native/` packages), callback trampolines
    (Lyric closures as C callbacks via a trailing `NativePtr[Byte]`
    userdata slot), and `llvm_ffi_self_test.l` (pthread round-trips
    under ASan).  N5.8 collections (D-progress-556,
    `llvm_collections_self_test.l`) and the N5 stdlib kernel twins
    (D-progress-557 / issue #4752: `Std.File` text I/O,
    `Std.Environment`, `Std.Process.runCapture`, `Std.Time` over
    exception-free Result/Option seams both kernel twins implement;
    `llvm_stdlib_self_test.l`) also ship.
- `lyric-compiler/lyric/llvm_*.l` — the native backend.  `Lyric.LlvmTir`
  (`llvm_tir.l`) lowers every function from the typed IR and
  `Lyric.LlvmCodegen` (`llvm_codegen.l`) drives it (types, instances, the
  runtime ABI); the AST lowering path is deleted (D1073), so a function the
  TIR lowering refuses fails the build with its reason (N0007).
- `lyric-rt/` — the native runtime C library (`lyric_rt.a`): ARC
  intrinsics, LyricString, NativeWeak upgrade, List/Map kernels, POSIX
  helpers, console writes, and a fork-join worker pool (`lyric_parallel.c`: `lyric_parallel_for`, `LYRIC_THREADS`) behind `Std.Parallel` (D202; `make -C lyric-rt test-tsan`, `scripts/ci/parallel-e2e.sh`), and the async scheduler `lyric_async.c`, cooperative by default with an opt-in multi-threaded mode (`LYRIC_ASYNC_THREADS=N`, D217; `make -C lyric-rt test-asan-async`, `scripts/ci/async-mt-e2e.sh`, `lyric-compiler/lyric/llvm_self_test_async_mt.l`).  On Windows (`x86_64-pc-windows-msvc`, D205) `lyric_win32.c`, `lyric_fs_win32.c`, `lyric_process_win32.c` (D208), and `lyric_sock_win32.c` with `lyric_tls_win32.c` (Winsock and Schannel, D209) replace `lyric_posix.c`, `lyric_fs.c`, `lyric_process.c` and `lyric_tls.c`; `make -C lyric-rt windows` cross-builds `build-x86_64-pc-windows-msvc/lyric_rt.lib` and the DLL-CRT `lyric_rt_md.lib` that AddressSanitizer builds link (D213) (INCLUDE/LIB naming an MSVC CRT and Windows SDK), `make -C lyric-rt test-windows WINE=wine` runs the C tests, and CMake builds it on a Windows host.  `make -C lyric-rt` builds it;
  `make -C lyric-rt test` runs its C unit tests.  The native bridge
  resolves it via `$LYRIC_RT_PATH`, the installed `lib/` layout, or the
  dev tree (`lyric-rt/build/lyric_rt.a`).
- `lyric-stdlib/std/_kernel_native/` — native-target stdlib kernels
  (`extern func` C-symbol boundary, D-N-007): each file declares the
  SAME package as its `_kernel/` twin and wins by basename in the
  native source loader (`Lyric.Emitter.findStdlibSourcesNative`).

Build: `make lyric` (Only required if you are actively making changes to the compiler source code under `lyric-compiler/`. If you are developing standard or ecosystem libraries, or writing user programs, you do not need to rebuild the compiler; you can simply use the pre-built installed release binary via `scripts/install.sh`).

Run tests:
```bash
# Run a specific self-test
make self-test NAME=parser

# Run the --target dotnet self-test set (needs ./bin/lyric from `make lyric`)
make test-emitter

# Run the native backend self-tests (needs clang and ./bin/lyric)
make test-native
```

#### Iteration loops — pick the smallest one that exercises your change

A full `lyric` binary rebuild is **stage-1 (self-hosted DLLs + CLI bundle) → AOT entry-point build**. The expensive part is stage-1, so don't rebuild more than the change needs. The
`Makefile` at the repo root wraps these with the gotchas baked in
(`make help` lists every target):

- **Inner loop — front-end changes** (lexer / parser / type checker /
  mode checker / formatter).  After editing a `lyric-compiler/lyric/**`
  compiler package, rebuild only the self-hosted DLLs and run the
  relevant self-test — no AOT binary required:
  ```
  make stage1-fast              # SKIP_CLI_BUNDLE=1 ./scripts/bootstrap.sh --stage 1
  make self-test NAME=parser    # compiles parser_self_test.l vs the new DLLs (~2s)
  ```
  The `*_self_test.l` consumers (run by the Emitter suite) are the fast
  feedback path: each compiles a single `.l` against the freshly built
  stage-1 DLLs in seconds.  Prefer adding/extending a self-test over a
  full end-to-end repro.

  **WARNING (#6331):** `stage1-fast` never rebuilds the CLI bundle or
  `./bin/lyric`.  After it, `./bin/lyric` still runs the OLD compiler —
  verify with `make self-test`, never `./bin/lyric` directly, until
  `make lyric` has run.  It also leaves the `<libdir>/selfhosted/Lyric.Compiler.dll`
  bundle stale: `lyric test` links that single bundle for compiler-package
  imports like `Msil.Bridge`, so a `@test_module` importing a compiler
  package you just edited still sees the OLD code until you run
  `make selfhosted-compiler` (re-emits just the bundle from source via
  the current `./bin/lyric`; no AOT rebuild needed).  `make self-test` and `make stage1-fast` both
  print a staleness warning (`make check-lyric-stale`) when a stage-1
  DLL is newer than `./bin/lyric`, but that warning is best-effort, not
  a substitute for rebuilding before trusting `./bin/lyric`.
- **End-to-end loop — CLI behaviour** (`lyric build/test/...`, ecosystem
  repros).  You need the AOT binary because user commands trampoline
  through it:
  ```
  make lyric                                  # stage1 + AOT -> ./bin/lyric
  ./bin/lyric test --manifest lyric-session/lyric.toml
  ```
  Equivalently by hand: `./scripts/bootstrap.sh --stage 1` then
  `dotnet build bootstrap/src/Lyric.Cli.Aot`.  **Rebuild both** after a
  compiler `.l` change or you'll run stale DLLs.
  `make lyric` also stages the self-hosted compiler as one
  `Lyric.Compiler.dll` bundle under `<libdir>/selfhosted/` (about 35 minutes on one core, #3086, #9852: slow, not hung) — needed by `lyric test`
  for `@test_module`s that reference module-level `pub val` constants
  from compiler packages.
  Skip it with `SKIP_SELFHOSTED_COMPILER=1 make lyric` when iterating
  on something else; re-stage later with `make selfhosted-compiler`.

`scripts/bootstrap.sh` honours `$TMPDIR`, so run it with whatever `$TMPDIR` your environment sets.

All language features are implemented in the self-hosted Lyric compiler under `lyric-compiler/lyric/`. The legacy F# bootstrap compiler has been completely removed. F# is completely gone. Do not add F# files, F# tests, F# CLI dispatch, or F# externs host shims. See the "No F# code allowed" section above for the full rule and rationale.

## Glossary (project-specific terms)

- **Opaque type** — a type whose representation is invisible outside its
  package and (per design) cannot be cracked by .NET reflection.
- **Exposed record** — a flat, host-visible, reflection-friendly record;
  the wire-level counterpart of an opaque type.
- **Projectable** — an opaque type with a compiler-generated exposed twin.
- **Wire** — a `wire { ... }` block declaring a compile-time DI graph.
- **Protected type** — Ada-style structurally-locked shared mutable state.
- **Distinct type** — `type X = Long` produces a nominally distinct type;
  `alias X = Long` does not.
- **Range subtype** — a numeric type narrowed to a contiguous range
  (`type Age = Int range 0 ..= 150`).
- **Contract** — `requires` / `ensures` / `invariant`; runtime asserts in
  `@runtime_checked` modules, SMT proof obligations in `@proof_required`.
- **Module / package** — synonyms here. A package corresponds to a directory.

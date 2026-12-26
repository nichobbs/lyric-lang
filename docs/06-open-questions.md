# 06 — Open Questions

This document collects unresolved design questions. Each entry should be resolved during Phase 0 (or explicitly deferred with rationale).

Format:
- **Question**: what's unresolved
- **Context**: why this matters
- **Options**: candidate resolutions
- **Constraints**: things any answer must satisfy
- **Recommendation**: a tentative direction (may be revised by Phase 0 review)

---

## Q001: Record vs class lowering on .NET

**Status:** RESOLVED — see `docs/09-msil-emission.md` §5 (16-byte heuristic with `@valueType`/`@referenceType` overrides).

**Question:** When does Lyric lower a record to .NET `readonly struct` vs `record class`?

**Context:** Small records benefit from value-type semantics (no allocation, copy on assignment). Large records benefit from reference semantics (cheaper to pass around). Some records contain async-unsafe state and should always be reference types.

**Options:**
1. Always `record class`. Simple. Loses value-type performance for small records.
2. Always `readonly struct`. Wins on small records; bad on large ones (excessive copying).
3. Heuristic based on size (e.g., ≤ 16 bytes → struct, else class).
4. Annotation-based (`@valueType` / `@referenceType` on the record).

**Constraints:**
- Must be consistent within a program (the same record can't be struct in some places and class in others).
- AOT compilation must work without runtime configuration.
- Generic monomorphization needs to be consistent.

**Recommendation:** Heuristic with annotation override. Default to struct for records with ≤ 16 bytes of fields, class for larger; allow `@valueType` and `@referenceType` annotations to force either. Document the threshold in the language reference. Accept that some users will need to annotate to get the behavior they want.

---

## Q002: Sealing opaque types against .NET reflection

**Status:** RESOLVED — see `docs/09-msil-emission.md` §7.2 (mangled field names + `[Lyric.Opaque]` + AOT trim + analyzer).

**Question:** What concrete .NET mechanism prevents reflection from inspecting opaque types' fields?

**Context:** `Type.GetFields()`, `Type.GetMembers()`, `Type.GetMembersWithSpecificFlags()` all expose private fields by default. Even with `BindingFlags.NonPublic`, reflection can read private fields. We need to ensure opaque types' fields cannot be enumerated by reflection.

**Options:**
1. Compile fields as locals inside a closure-style closure object that has no public surface. Heavy on allocation.
2. Use `[CompilerGenerated]` attributes that AOT respects but JIT may not honor.
3. Mark opaque type members with custom attributes and use Native AOT trim warnings to flag reflection attempts. Doesn't fully prevent attacks but catches accidents.
4. Emit fields as `internal` to a separate AOT-trimmed assembly. The opaque type's "real" implementation lives in an assembly that user code can't reference.
5. Use `RuntimeHelpers.PrepareConstrainedRegions` or other mechanisms. Probably misuse of those APIs.
6. Accept that determined attackers can break opacity; the goal is to make accidental breakage impossible.

**Constraints:**
- Native AOT compatibility required.
- Performance penalty must be acceptable (no allocation per opaque type instance).
- Must work in JIT mode too (development builds).

**Recommendation:** Combination approach. (a) Lyric emits opaque type fields with names that are syntactically illegal in C# (e.g., `<lyric>$balance`). (b) The fields are marked with custom attributes that LSP/IDE tools respect to hide them. (c) Native AOT mode trims reflection metadata for these types, making reflection access impossible at runtime. (d) Document the JIT-mode caveat: malicious code with reflection can break opacity in JIT; AOT mode is required for full guarantee.

This isn't perfect but it's the best `.NET` lets us do without a runtime modification.

---

## Q003: Projection cycle handling

**Status:** RESOLVED — see decision log D026.

**Question:** What is the syntax for breaking projection cycles?

**Context:** If `User` is `@projectable` and contains a `Team` field, and `Team` is `@projectable` and contains a `members: slice[User]` field, the projection graph cycles. The auto-generated views would recurse infinitely.

**Options:**
1. Detect cycles and reject at compile time; force user to manually break them.
2. Default to a "shallow projection": cycles are broken by emitting opaque handles for the cyclic field.
3. Annotation `@projectionBoundary` on a field, breaks the cycle by emitting an ID reference instead of the full projection.
4. Generate two views: full (one level deep) and reference (just IDs).

**Constraints:**
- Must produce a serializable graph (JSON, SQL).
- Must not surprise users who add a cyclic relationship later.

**Recommendation:** Option 3 with mandatory annotation. When the compiler detects a cycle in `@projectable` types, it requires the user to mark one side with `@projectionBoundary(asId)` or similar. The compiler emits an error pointing at the cycle, identifying both sides, and asking the user to choose. Better to make this explicit than silently produce a different graph than the user expected.

---

## Q004: Generic constraint markers

**Status:** RESOLVED — see decision log D034.

**Question:** What is the exhaustive list of built-in constraint markers for generics?

**Context:** `where T: Comparable + Default` style constraints. We need to define what built-in markers exist and what they mean.

**Options:**
- Minimal set: `Equals`, `Compare`, `Hash`, `Default`, `Copyable`, `Send` (for thread safety)
- Larger set including `Numeric`, `Add`, `Sub`, `Mul`, `Div`, `Iterable`, etc.
- All constraints are user-defined interfaces; no built-ins beyond what fundamental.

**Constraints:**
- Must align with `derives` clauses on distinct types (so a `T derives Add` distinct type satisfies `where T: Add`).
- Must be implementable with monomorphized generics.
- Must not require runtime dispatch.

**Recommendation:** Two-tier approach. Built-in markers are: `Equals`, `Compare`, `Hash`, `Default`, `Copyable`, `Send`, `Add`, `Sub`, `Mul`, `Div`, `Mod`. These are markers that map to specific lowering patterns (operator overloading for arithmetic, structural equality for `Equals`, etc.). User-defined interfaces work as constraints too, but bringing the cost of indirect dispatch unless the implementation is monomorphizable. Document the performance distinction.

---

## Q005: Async with non-record `inout` parameters

**Status:** RESOLVED — see `docs/09-msil-emission.md` §11.4 (use-after-await analyser rejects; pre-await use is fine).

**Question:** What happens when an `async` function has an `out` or `inout` parameter whose type is a value type, and the function awaits?

**Context:** `async` functions on .NET become state machines. `out`/`inout` parameters are by-reference. Holding a reference across an await point is unsafe in general (the referent could be on a stack frame that's gone by the time the await resumes).

**Options:**
1. Disallow `out`/`inout` on async functions entirely. Forces `Result`-based output.
2. Disallow only across awaits (analyze whether the parameter is used after any await). Allows simple cases.
3. Promote `out`/`inout` parameters to heap-allocated boxes for async. Works always, has runtime cost.
4. Restrict to reference-type parameters only.

**Constraints:**
- Must be safe (no use-after-free or torn writes).
- Should not force programmers into awkward patterns.

**Recommendation:** Option 2 with diagnostic. The compiler analyzes async functions; if an `out` or `inout` parameter is used after any await point, emit a compile error suggesting the function return a `Result` instead. Pre-await use is fine. This is restrictive enough to be safe but allows the common patterns where output parameters are populated before any I/O.

---

## Q006: `?` operator in non-error-returning functions

**Status:** RESOLVED — see decision log D027.

**Question:** What does `?` do when used inside a function that doesn't return `Result` or nullable?

**Context:** `?` is the early-return operator. If the enclosing function doesn't return a compatible error type, where does the early return go?

**Options:**
1. Compile error — `?` requires a compatible return type.
2. Implicit panic — `?` on `Err` raises a `Bug`.
3. Implicit unwrap — `?` on `Err` panics; on `Ok`, extracts value.

**Constraints:**
- Must be unambiguous in source.
- Must not silently change error-handling behavior.

**Recommendation:** Option 1. If the enclosing function returns `T`, `?` on a `Result[T, E]` is a compile error. The user must use `match`, `?` with appropriate function signature, or `unwrap()` (which is explicitly panicking). Don't conflate `?` with `unwrap()`.

---

## Q007: `var` capture across async boundaries

**Status:** RESOLVED — see `docs/09-msil-emission.md` §11.5 (snapshot by value; cross-await write requires `protected type` or stdlib `Atomic[T]`).

**Question:** How are mutable local variables (`var`) handled when captured by an `async` closure or spawned task?

**Context:** Capturing `var` by reference across an await point is a race condition; capturing by value loses the mutability semantics the user expected.

**Options:**
1. Reject capturing `var` in async closures entirely.
2. Capture by value (snapshot at closure creation); subsequent mutations don't affect the closure.
3. Capture by reference but emit thread-safety warnings.
4. Require explicit `mut` annotation on captures, with synchronization mechanism.

**Constraints:**
- Must be safe by default (no race conditions in straightforward code).
- Should not require explicit synchronization for the common case (no concurrent access).

**Recommendation:** Option 2 with explicit option. Capturing `var` defaults to by-value snapshot at closure creation. If the user wants by-reference capture, they wrap the value in a `protected type` (or a stdlib `Atomic[T]`) and capture the protected reference, which has its own concurrency contract.

---

## Q008: Concurrent `func` calls on protected types

**Status:** RESOLVED — see `docs/09-msil-emission.md` §17.4 (`ReaderWriterLockSlim` if any `func`, else `SemaphoreSlim`).

**Question:** Can multiple callers invoke `func` (non-mutating) operations on a protected type concurrently?

**Context:** Ada's `protected` distinguishes between `entry`/`procedure` (exclusive) and `function` (concurrent reads). C# `lock` is exclusive only. Reader-writer locks allow concurrent readers but cost more on the implementation side.

**Options:**
1. All operations on a protected type are exclusive (simplest, matches C# `lock`).
2. `func` operations are concurrent (reader-writer lock semantics, matches Ada).
3. Annotation per operation: `concurrent func` opts in.

**Constraints:**
- Must be safe (no torn reads, no race with concurrent writers).
- Implementation cost for the compiler is real but bounded.

**Recommendation:** Option 2. The Ada precedent is solid and the performance benefit is real for read-heavy workloads. Implementation: emit a `ReaderWriterLockSlim` instead of a `SemaphoreSlim` for protected types that have any `func` declarations. Document the cost (slightly slower than exclusive locks) and the benefit (concurrent reads).

---

## Q009: Protected type lowering details

**Status:** RESOLVED — see `docs/09-msil-emission.md` §17.1–17.3 (`SemaphoreSlim` plus condition variables for `when:` barriers).

**Question:** How exactly does `protected type` lower to .NET primitives?

**Context:** Need to settle on the runtime mechanism for mutual exclusion, barrier evaluation, and condition signaling.

**Options:**
1. `SemaphoreSlim` for exclusion + condition variables for barriers. Standard, well-understood.
2. `Channel<T>` from System.Threading.Channels — match against barriers via message passing.
3. Custom runtime types optimized for the protected-type pattern.

**Constraints:**
- Performance must be acceptable for high-contention scenarios.
- Must integrate with .NET cancellation.
- Must support both sync and async callers.

**Recommendation:** Option 1 in v1. `SemaphoreSlim` is well-tested and supports async natively. Barrier evaluation: re-check after every entry/func completes, with waiting tasks queued by registration order. Custom optimizations come later if profiling shows they're needed.

---

## Q010: Task vs ValueTask selection

**Status:** RESOLVED — see `docs/09-msil-emission.md` §14.2 (default `Task<T>`; `@hot` opts into `ValueTask<T>`).

**Question:** When does an `async` function compile to `Task<T>` vs `ValueTask<T>`?

**Context:** `ValueTask<T>` avoids allocation in the common synchronous-completion case. `Task<T>` is more general and supports continuations naturally.

**Options:**
1. Always `Task<T>`. Simpler, slower in hot paths.
2. Always `ValueTask<T>`. Avoids allocation but has subtle correctness issues if awaited multiple times.
3. Heuristic: ValueTask for short, simple functions; Task for everything else.
4. Annotation-based opt-in to ValueTask.

**Constraints:**
- Must not introduce subtle bugs (awaiting a ValueTask twice is undefined behavior).
- Performance should be competitive with hand-tuned C# async.

**Recommendation:** Option 4 with default to `Task<T>`. The compiler defaults to `Task<T>` for safety. Functions annotated `@hot` (or whatever final naming) compile to `ValueTask<T>` and the compiler emits diagnostics if the awaited result is used in patterns that would re-await. This avoids the foot-gun while making the optimization available.

---

## Q011: Standard library API surface

**Status:** RESOLVED — see decision log D040.

**Question:** What is the v1.0 standard library API surface, and what stability guarantees apply?

**Context:** The standard library is the user's first impression of the language. Too small and users complain about reaching for FFI; too large and we commit to maintaining things forever.

**Constraints:**
- Must cover the common needs of REST API services.
- Must be implementable without language features beyond what v1 ships.
- Must be SemVer-stable from v1.0.

**Resolution:** `@stable(since="1.0")` / `@experimental` annotation system (D040). Every `pub` item in `lyric-stdlib/std/` is now annotated. Bootstrap-grade items (`Std.Testing.Property`, `Std.Testing.Snapshot`, `Std.CoreProof`, plus HTTP retry/cancel/timeout variants and time DTO helpers) are `@experimental`. Core modules (errors, parse, collections, string, console, file, iter, math, stream, log, path, environment, app, directory, JSON, and the stable HTTP/time surface) are `@stable(since="1.0")`. The compiler enforces that stable pub functions do not call experimental ones (S0001). `lyric public-api-diff` treats experimental removals as non-breaking. See `docs/10-stdlib-plan.md` §"Stability cut" for the full cut list.

**Follow-up audit:** `docs/57-stdlib-ecosystem-library-review.md` (2026-07) re-examines the shipped stdlib and ecosystem library surface against later idioms (`import extern`/`.new()`, D115/D118 aspect rows) and catalogues test-coverage and FFI-modernization gaps, including some `@stable` core I/O modules (`file.l`, `directory.l`, `http.l`) that turn out to have no dedicated test file despite the stability marker.

---

## Q012: Package registry

**Status:** RESOLVED — see decision log D-progress-030 (NuGet
piggyback) and D-progress-031 / D-progress-077 (embedded
`Lyric.Contract` resource + `lyric.toml` manifest + `lyric publish`
/ `lyric restore`).

**Question:** Where do Lyric packages live?

**Options:**
1. NuGet (reuse existing infrastructure, implies .NET-only forever)
2. Custom registry (more flexibility, more infrastructure to maintain)
3. Git-based (no central registry; dependencies are git URLs)
4. Multiple, with NuGet as the default

**Constraints:**
- Must support SemVer resolution.
- Must support private registries for enterprise users.
- Should be simple to mirror or proxy.

**Resolution:** Option 1 (NuGet piggyback) shipped during Tier 3.
The bootstrap takes the "TypeScript on npm" route: every Lyric
package emits a standard `.nupkg` carrying its DLL plus an
embedded `Lyric.Contract` managed resource describing its `pub`
surface (since replaced by the package interface, docs/70 and D1574).
`lyric.toml` is a thin manifest that the package
manager lowers to a generated `<PackageReference>` `.csproj`;
`lyric publish` runs `dotnet pack`, `lyric restore` runs `dotnet
restore`.  Private feeds, signing, and credential helpers come
free from NuGet's existing infrastructure.  Build-time
consumption of restored Lyric packages — wiring `lyric build`'s
import resolver to read the embedded contract resource from a
NuGet-restored DLL — is the remaining follow-up tracked under
Tier 6 in `docs/12-todo-plan.md`.

---

## Q013: Doctest semantics

**Status:** RESOLVED — see decision log D028.

**Question:** How are code examples in doc comments executed?

**Context:** Rustdoc compiles and runs all code blocks in doc comments by default. This is great for keeping examples accurate but slows compilation.

**Options:**
1. All ` ```lyric ` blocks are doctests, run on `lyric test`.
2. Opt-in via `// doctest` annotation.
3. Opt-out via `// no_test` annotation, default-on.

**Recommendation:** Default-on, opt-out via `// no_test`. Match Rust's pattern. The cost is real but the benefit (examples don't bit-rot) is high.

---

## Q014: Operator overloading via traits/interfaces

**Status:** RESOLVED — see decision log D029.

**Question:** Can users implement `Add`, `Sub`, etc. on their own types, or only `derive` them on numeric distinct types?

**Context:** Lyric explicitly rejects user-defined operators (D019, D-some-number for op overloading). But `derives Add` on a distinct numeric type permits `+` on values of that type. What about user types that aren't numeric distinct types but want `+` for some reason (matrices, vectors, etc.)?

**Options:**
1. Only `derives` on distinct types, no impl-based operator overloading.
2. Allow `impl Add for MyType` to define `+`.
3. Allow it but only for types in the standard library.

**Constraints:**
- Must not become a footgun (custom `+` for "stream insertion" etc.).
- Should support legitimate use cases (vector math, matrix math).

**Recommendation:** Option 2, but the trait-based operator implementations are restricted to numeric semantics. `Add[T] for MyType` requires `MyType + MyType -> MyType` and is documented as having numeric algebra semantics; weird overloading is socially discouraged via convention rather than mechanically prevented.

---

## Q015: Error trait

**Status:** RESOLVED — see decision log D030.

**Question:** Is there a built-in `Error` interface that error types implement?

**Context:** Rust has `std::error::Error`. Provides `.source()`, `.description()`, integrates with `?` and printing.

**Options:**
1. Built-in `Error` interface with a defined contract.
2. Errors are just any type used in `Result[_, E]`; no requirement.
3. Auto-derive `Display`, `Debug` for error types.

**Recommendation:** Option 1 + 3. Define a small `Error` interface in `std.core` (`message(): String`, optional `source(): Error?`). Auto-derive on `union` types used in `Result`. Required to implement on user-defined error types.

---

## Q016: Coercion of non-async to async

**Status:** RESOLVED — see decision log D031.

**Question:** Can a synchronous function be passed where an async function is expected?

**Context:** `interface Repository { async func findById(...): T? }`. Can a synchronous implementation satisfy this? Trivial wrapping (`return Task.fromValue(syncResult)`) works, but it's verbose.

**Options:**
1. Implementations must match exactly: async satisfies async, sync satisfies sync.
2. Sync auto-lifts to async (the compiler wraps the return).
3. Async auto-lowers to sync via `.result` (blocks; unsafe in async context).

**Recommendation:** Option 2. Sync implementations of async-declared interface methods are accepted; the compiler wraps the return value. This is ergonomic and harmless. The reverse (async auto-blocking) is rejected — explicit `.await()` (with potential deadlock) only.

---

## Q017: Newtype derives for non-numeric distinct types

**Status:** RESOLVED — confirmed by language reference §2.3 as written; no design change required.

**Question:** What does `derives Compare, Hash` give a non-numeric distinct type?

**Context:** `type UserId = Long derives Compare, Hash`. The `Compare` and `Hash` derive should give comparison and hashing, not numeric arithmetic.

**Constraints:**
- Must not implicitly enable arithmetic (`UserId + UserId` should fail even if `Long` supports it).
- Must integrate with collections (`Map[UserId, X]` should work).

**Recommendation:** Settled in language reference §2.3 — the derive set explicitly lists what's allowed. `Compare` and `Hash` work for any underlying type that supports them. `Add`, `Sub`, etc. are separate derives. The language reference wording is correct; this Q is about confirming the design holds at implementation time.

---

## Q018: Module docstrings vs item docstrings

**Status:** RESOLVED — see decision log D032.

**Question:** What's the syntax for module-level documentation?

**Context:** Item docs use `///`. Module docs need a different prefix because they precede the package declaration or come before any item.

**Options:**
1. Rust-style `//!` for module docs, `///` for items.
2. `////` for module docs.
3. `@doc("...")` annotation on the package declaration.

**Recommendation:** Option 1. Match Rust's pattern; it's well-established and documentation tooling handles it cleanly.

---

## Q019: Pattern matching on protected types

**Status:** RESOLVED — see `docs/09-msil-emission.md` §17.5 (rejected at type-check; no IL emitted).

**Question:** Can pattern matching access fields inside a protected type?

**Context:** Pattern matching on the *outside* of a protected type (binding it as a name) is fine. But `match queue { case TokenBucket { tokens: t, ... } -> ... }` would access state without going through an entry, breaking mutual exclusion.

**Recommendation:** Reject pattern matching that destructures protected types. Force users to call entries that read state and pattern-match on the result. Document this clearly with examples.

---

## Q020: SMT solver licensing

**Status:** RESOLVED — see decision log D033.

**Question:** Z3 (MIT) or CVC5 (BSD-3)? Both are good; both are free.

**Context:** Phase 4 work, but worth deciding early so users know what they're depending on.

**Considerations:**
- Z3 is more battle-tested. Microsoft Research, well-maintained, used in widely-deployed verification systems (Dafny, F*).
- CVC5 has a more permissive license and slightly better performance on some quantifier-heavy queries.
- Both have .NET bindings of varying quality.
- Either choice can be revisited if problems emerge.

**Recommendation:** Z3 for v2.0 (when the proof system ships). The maturity and Dafny precedent are decisive. Bindings can be improved if needed.

---

## Q021: `where`-clause activation in the bootstrap compiler

**Status:** RESOLVED — all sub-questions shipped. The final gap (distinct types' `derives` lists not propagating through `satisfiesMarker`) was closed 2026-05-04: `DistinctTypeInfo` now carries a `Derives` field (populated from `dt.Derives` in `Emitter.fs`); `satisfiesMarker` checks it as Path 1 before the primitive table. Tests `distinct_type_derives_hash_satisfies_where`, `distinct_type_derives_compare_satisfies_where`, and `distinct_type_without_derives_fails_bound` added to `WhereClauseTests.fs`.

**Question:** What is the concrete plan to lift the Phase 1 deferral of `where` clauses with the D034 marker set, so that native `Std.HashMap[K, V] where K: Hash + Equals`, `Std.Sort[T] where T: Compare`, etc. become expressible in Lyric source?

**Context:**

`docs/05-implementation-plan.md` §"Language subset for Phase 1" explicitly defers generic constraints. D034 fixes the closed marker set (`Equals`, `Compare`, `Hash`, `Default`, `Copyable`, `Add`, `Sub`, `Mul`, `Div`, `Mod`). D038 commits to native stdlib data structures; G3 in `14-native-stdlib-plan.md` §4.1 names this lift as the single largest gating item before P2 of the migration can begin.

**Sub-questions:**

1. **Type checker.** Does the existing `where`-clause parser surface (already accepted in syntax) plumb through to the type checker, or is it a stub that throws on first use?
2. **Marker dispatch lowering.** Per `docs/09-msil-emission.md` §9.4, generic constraints lower to interface dispatch on the marker interfaces. Are those interface types defined yet for the D034 markers?
3. **Built-in primitive coverage.** `Int`, `Long`, `String`, `Double` need to auto-satisfy `Hash`, `Equals`, `Compare`, `Default`. Where in the type checker / stdlib registration should that auto-satisfaction live?
4. **Monomorphisation interaction.** D035 documents per-call-site monomorphisation as the bootstrap strategy. Does monomorphisation of `f[T] where T: Hash` reduce to "find the concrete `T`, look up its `Hash` impl, inline a direct call"? Confirm before implementing.
5. **User-defined interface constraints.** D034 admits user-defined interfaces as `where` constraints. Same path as marker dispatch, or separate?

**Constraints:**

- Must not destabilise existing M1.4 monomorphisation (D035).
- Must produce code that the AOT-first principle (`docs/09-msil-emission.md` §1) accepts.
- Should match the precedence chosen by D034: mark the type checker's slot for new markers as closed; reject `where T: Iterable` (etc.) at parse / resolve time per D034's "closed list" language.

**Recommendation:** Single-PR design proposal under `docs/proposals/q021-where-clauses.md` covering sub-questions 1-5, then implementation. Estimated 3-4 weeks of compiler work (per `14-native-stdlib-plan.md` §4.1). Begin toward end of P0 of the native stdlib migration so it lands before P1 needs it.

**Resolution status (2026-05-03 audit):**

1. **Type checker.** SHIPPED. `Lyric.TypeChecker/Checker.fs:214` (`checkWhereClause`) plumbs the parser-level `where` clause through to definition-time well-formedness checks: `T0050` for unknown type parameters, `T0051` for unknown markers / non-interface constraints. No stub-throw.
2. **Marker dispatch lowering.** PARTIAL / divergence from §9.4. The bootstrap does **not** define interface types per marker; instead `Lyric.Emitter/Codegen.fs:630` (`satisfiesMarker`) is a closed lookup table mapping each D034 marker name to a predicate over the candidate CLR type. Enforcement is by predicate at the call site (see #4), not by interface dispatch. Pragmatically equivalent for primitive monomorphisations, but `09-msil-emission.md` §9.4's "interface dispatch" wording overstates what shipped — update §9.4 or the emission story when interfaces actually do the work.
3. **Built-in primitive coverage.** SHIPPED. `satisfiesMarker` (Codegen.fs:630-645) hard-codes the auto-satisfaction table: `Add/Sub/Mul/Div/Mod` → numeric primitives, `Compare` → ordered primitives + `String`, `Hash`/`Equals`/`Default` → any primitive or `String`.
4. **Monomorphisation interaction.** SHIPPED. `Lyric.Emitter/Codegen.fs:3043` and `:3368` invoke `checkBounds` immediately before `MakeGenericMethod`, raising `B0001` (build-aborting `failwithf`) when an inferred type-arg fails its declared marker. No interface dispatch, no runtime indirection — direct predicate check at codegen, then a fully-resolved `Callvirt` to the monomorphised target.
5. **User-defined interface constraints.** SHIPPED (2026-05-04, option (b)). `satisfiesMarker` (Codegen.fs) now falls through to `ctx.Impls` when the marker name matches a same-package interface in `ctx.Interfaces`. `ctx.Impls` is a `Dictionary<System.Type, HashSet<string>>` populated in Emitter Pass A.5 next to each `AddInterfaceImplementation` call, so codegen never has to call `TypeBuilder.GetInterfaces()` (unsupported pre-seal — was the original blocker). `where T: Greeter` with `impl Greeter for Bird` now type-checks AND lowers; `where T: Greeter` with a non-implementing record still fails B0001 at codegen, but the error is now correct (the type really doesn't satisfy the bound) rather than the prior "user interfaces always fail" footgun. Imported interfaces and cross-package impls remain untracked — they require an extension to the contract metadata that the audit didn't surface as a need.

**Implication for D038 / native stdlib G3.** The marker-only path covers `HashMap[K, V] where K: Hash + Equals` and `Sort[T] where T: Compare` for primitive and distinct-type `K`/`V`/`T`. The G3 gating item from `14-native-stdlib-plan.md` is fully unblocked for all same-package type arguments. Cross-package distinct types and imported interfaces remain untracked in the contract metadata — a follow-up for the Phase 5 re-host.

**Revisions:**
- 2026-05-03: Audit against the shipped compiler. Sub-questions 1, 3, 4 confirmed SHIPPED; #2 reclassified PARTIAL (lookup table, not interface dispatch); #5 reclassified NOT SHIPPED with the silent-B0001 footgun called out. Distinct-types/derives gap added as a follow-up. Status flipped from OPEN to PARTIALLY RESOLVED.
- 2026-05-04: Sub-question #5 SHIPPED. The distinct-types `derives` gap closed: `DistinctTypeInfo.Derives` field added; `satisfiesMarker` consults it as Path 1. `09-msil-emission.md` §9.4 updated to describe the bootstrap lookup-table approach (not interface dispatch). Status flipped to RESOLVED.

---

## Q022: Generic-aware re-export, opaque wrapping, and BCL dispatch

**Status:** PARTIALLY RESOLVED. The practical blocker — `collections.l`'s 5 declarations couldn't migrate to `_kernel/` — was unblocked without implementing `pub use` proper. The work landed in PR #93 (transitive symbol propagation in the artifact compiler + cross-artifact selector-alias resolution); the kernel-boundary ratchet is now at 0. Sub-questions 1-4 below remain open as language work for future stdlib evolution.

**Question:** What is the supported pattern for moving a generic `extern type` (e.g., `List[T] = "System.Collections.Generic.List`1"`) from a public stdlib package into the audited `_kernel/` extern boundary while keeping the user-facing API ergonomic?

**Context:**

D038 closed P0/4b with one file unmigrated: `collections.l`. Its `extern type List[T]` and `extern type Map[K, V]` are widely-used public surface (`iter.l`, `CollectionTests.fs`, future user code) accessed via BCL method dispatch (`xs.add`, `xs.count`, `xs[i]`, `m.containsKey`, `m[k]`). A spike during PR #87 confirmed the natural patterns don't work in M1.4:

1. **`pub use Std.Kernel.Type` re-export.** Spec §9.3 documents this; parser accepts (`FileHeadTests.fs:148`); typechecker treats `pub use Std.X.Y` as an attempt to import package `Std.X.Y` (looking for the file `std/x/y.l`) rather than re-exporting symbol `Y` from package `Std.X`. Diagnostic: `E900: cannot locate lyric source for stdlib module 'Std.SpikeInner.SpikeFoo'`.

2. **Opaque-wrap with internal BCL dispatch.** Declaring `pub opaque type List[T] { inner: RawList[T] }` and writing `pub func List.add[T](xs: in List[T], item: in T) { xs.inner.add(item) }` fails with `System.NotSupportedException: TypeBuilder generic instantiation does not support resolving members`. The codegen path at `Codegen.fs:1019` calls `recvTy.GetMethods()` on the open generic `RawList[T]`; that reflection call isn't supported during emit.

3. **Opaque-wrap routed through `@externTarget` host helpers.** Replacing `xs.inner.add(item)` with `hostListAdd(xs.inner, item)` (where `hostListAdd[T]` is `@externTarget("System.Collections.Generic.List`1.Add")` in the kernel) typechecks but breaks UFCS dispatch from callers: `acc.add(x)` with `acc: List[U]` resolves to "no method 'add' on type Object" rather than dispatching to the static `List.add[T]` function via UFCS.

**Sub-questions:**

1. **`pub use` semantics.** Should `pub use Std.X.Y` be (a) re-export of symbol `Y` from package `Std.X`, or (b) re-export of all public items from package `Std.X.Y`? Spec implies (a); parser accepts (a); typechecker implements (b). Reconcile and wire through.
2. **Opaque-type emit + reflection.** When the emitter emits an opaque type whose field is a generic extern (`inner: RawList[T]`), what's the correct `TypeBuilder`-aware path for `xs.inner.<method>` dispatch? D035 documents per-call-site monomorphization; this case isn't covered.
3. **UFCS dispatch on opaque-with-generic-param.** When the type checker sees `acc.add(x)` with `acc: List[U]` (opaque, with generic parameter), should it dispatch to `List.add[T]` via UFCS even though the type is opaque? Today it stops at `Object`.
4. **Generic `@externTarget` on BCL generic methods.** The existing `tryGetValue[K, V]` shows that `@externTarget("System.Collections.Generic.Dictionary`2.TryGetValue")` works at call sites with concrete `K, V`. Confirm this remains the case from inside another generic Lyric function body (the failing scenario above suggests no).

**Constraints:**

- Must not break the existing `xs.add(item)`, `xs.count`, `xs[i]` user-facing surface for `List[T]` / `Map[K, V]`.
- ~~Must allow the 5 declarations in `collections.l` to move into `_kernel/`.~~ Achieved in PR #93 via transitive symbol propagation (no new language feature required).
- Should not require special-casing `List` / `Map` in the compiler — the pattern should generalize to future opaque-wrapped generic externs.

**Recommendation:** Original recommendation (do `pub use` first) was overtaken: PR #93 found that `collections.l` could be relocated by making the *artifact compiler* propagate transitive symbols, without changing language semantics. The remaining sub-questions become relevant only when:

- A future module wants `pub use Std.X.Y` to expose a single named symbol (instead of relying on transitive walking — the latter exposes everything from the kernel package, which is fine for kernel boundaries but coarse for general use).
- A future module wants opaque wrapping of a generic `extern type` with method dispatch on the wrapper — this still hits the M1.4 codegen limitations described above.

**Revisions:**

- 2026-05-04: Practical blocker resolved by PR #93 without implementing `pub use`. Status flipped from OPEN to PARTIALLY RESOLVED.

---

## How to resolve these questions

Phase 0 work assigns each question to an owner. Resolution happens in any of:
- A short design document under `docs/proposals/`
- An update to the relevant section of the language reference
- An update to the decision log

Resolved questions move from this document to the decision log. New questions surface during implementation; they go here.

---

## JVM-specific questions

JVM-platform open questions (Q-J001–Q-J008 and later) are maintained in
`docs/18-jvm-emission.md` §"Open questions".  They live there because they
require JVM domain context to evaluate.

**Q-J005 — opaque-type Java facade** is now RESOLVED: `lowerOpaqueFacade`
shipped in `lyric-compiler/jvm/lowering.l` (D-progress-226).  The entry in
`docs/18-jvm-emission.md` Appendix B is updated accordingly.

All other Q-J entries remain open; see `docs/18-jvm-emission.md §"Open
questions"` for their current status.

---

## Match pattern questions (Q-MP-001 and later)

---

## Q-MP-001: Const pattern syntax and scoping

**Status:** RESOLVED → D-progress-523; codegen representation codified in D101.

**Decision:** `@Ident` syntax adopted. `case @NAME ->` in a match arm compares the scrutinee against the compile-time value of `val`/`const NAME`. The `@` prefix is unambiguous: it cannot precede an identifier in annotation or binding-pattern contexts. The referenced name must resolve to a `val` initialised with a literal (or a `const` declaration); dynamic vals (T0069), generic vals (T0071), non-val names (T0072), and type mismatches (T0068) are rejected at type-check time. The type checker validates the const pattern but retains the `PConstRef` node; each backend lowers it to the same comparison as a literal pattern (no runtime overhead). The choice to keep `PConstRef` through to codegen rather than rewrite to `PLiteral` at type-check is recorded in D101 (docs/03). See `docs/46-const-patterns.md` for the complete design.

---

## JS / WASM Component Model questions

WASM-target and JS-integration questions (Q-JS-001–Q-JS-009) are maintained in
`docs/35-js-wasm-component-sketch.md` §13.  They live there because they
require WASM Component Model domain context to evaluate.  Q-JS-001, Q-JS-003
and Q-JS-005 are resolved (§13.1, D-progress-1028); Q-JS-004 is resolved
(D-progress-1036); Q-JS-006 is resolved (D184, the async ABI) and Q-JS-008 is resolved (fetch-backed `Std.Http` twin, in-memory WASI filesystem); Q-JS-002, Q-JS-007 and Q-JS-009 remain open and none blocks implementation (§13.2).

---

## Workspace and native dep questions

Workspace and native dep elimination open questions (Q-W-001–Q-W-004) are
maintained in `docs/38-workspace.md` §8.  They live there because they require
workspace and registry design context to evaluate.  Q-W-001 is resolved
(D108), Q-W-003 and Q-W-004 are moot, and Q-W-002 is open.

---

## Source generator questions

Source generator open questions (Q-SG-001–Q-SG-004) are maintained in
`docs/40-source-generators.md` §10.  They live there because they require
source-generator design context to evaluate.  All Q-SG entries are still
open; the consumer side of `@generate` shipped in D150 and D151.

---

## Typed IR and package interface questions

Open questions for the compiler restructure (Q-TIR-001–Q-TIR-006) are
maintained in `docs/70-typed-ir-and-package-interfaces.md` §15 (D267). They
cover internal-error gating, assuming runtime-checked postconditions in
proofs, eliding discharged preconditions, a file-private tier, an advisory
call-site checker plugin point, and how the interface carries wire and config
templates. Q-TIR-001 is resolved (D338, D347), Q-TIR-002 is resolved
(D1216: a `@proof_required` caller assumes only `Proven` or `@axiom`
postconditions), and Q-TIR-006 is resolved (D1186: the template's TIR with
its parameters). Q-TIR-003 to Q-TIR-005 are open.

---

## UI library questions

UI library open questions (Q-UI-001–Q-UI-011) are maintained in
`docs/65-ui-library-sketch.md` §16.  They live there because they require
the UI application-model context (D137) to evaluate.  All are resolved:
Q-UI-011 by compiler fixes (the cross-package generics gaps), Q-UI-001 to
Q-UI-010 by D138.

---

## JVM stdlib portability questions

**Q-JVM-001 (resolved by D-progress-1010):** `Std.Environment.setVar` was
marked `@stable(since = "1.0")` while its JVM implementation
(`lyric-stdlib/std/_kernel_jvm/environment_host.l`) was a silent no-op — the
JVM platform has no portable `setenv` equivalent, and callers who set a
variable before calling library code silently saw the old value. `setVar`
now keeps its `@stable` status: it is backed by a process-wide overlay on
JVM (`envOverlay`, consulted by `getVar` and copied onto every
spawned `Std.Process` child's environment) that is observably equivalent to
the real environment-block mutation `setVar` performs on dotnet and native.
See D-progress-1010 and issue #7546.

---

## Maven protocol test coverage

**Q-MV-001 (open):** The three pure helpers in `cli_restore.l` —
`jsonEscape`, `buildMavenResolverRequest`, and `extractMavenJarPaths` — have
non-trivial string-manipulation logic and implicit invariants (compact-JSON
protocol, unescape order) but no `@test_module` coverage.

The blocker is that these functions are private to the `Lyric.Cli` package and
depend on `MavenSection` (from `Lyric.Manifest`), so a standalone `@test_module`
cannot import them without either making them `pub` or extracting them into a
separate `Lyric.MavenProtocol` package.

Tracked in review issue #3549.  Resolution options:
- Extract to a `Lyric.MavenProtocol` package with `pub` visibility and a
  dedicated `maven_protocol_self_test.l`.
- Make the helpers `pub` in `cli_restore.l` and test from a `cli_restore_self_test.l`
  (accepts the full `Lyric.Cli` import closure).

---

## FFI ergonomics improvements

**Q47-001–Q47-004 (import extern syntax) — resolved, see D116.**
See `docs/47-import-extern-syntax.md` for the full design and
`docs/03-decision-log.md` D116 for the resolution of all four questions
(full-FQN namespace syntax, local-shadows-external collision handling,
external types excluded from the public API surface, `import extern`
allowed in `pub use`). Parser support shipped in PR #3728; type-checker
integration (Phase 2) shipped in commit `a64e649` (#4714, 2026-07-03).

**Q48-001–Q48-002 (Constructor shorthand — generic and async constructors):**
See `docs/48-constructor-shorthand.md`. `.new(args)` calls on external types
now work on both MSIL and JVM (D-progress-530). Remaining open questions:
- Q48-001: Generic constructors (`List[T].new(capacity)`; requires template instantiation; part of Q022-4).
- Q48-002: Async constructors (`async T.new(...)`); `docs/48` records this as not planned.

(Q48-004 was resolved on 2026-07-10; see `docs/48`.)

(Q48-003 — static factory methods — is resolved, see D117: already reachable
via ordinary auto-FFI method calls, no special syntax needed.)

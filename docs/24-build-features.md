# 24 — Build Features (compile-time gating)

**Status:** Shipped — v1 surface fully implemented end-to-end
in the F# bootstrap (PR #206) with the self-hosted manifest /
CLI mirror.
**Implementation:** prerequisite for `docs/25-config-blocks.md` and
`docs/26-aspects.md`. No phase commitment yet; can land any time after
M5.1 stage 5'.
**Decision-log entry:** D045.

> **v1 scope note.** The first implementation ships a deliberately
> narrow subset of the design below: `[features]` with a `default`
> array (no implication arrays); `@cfg(feature = "X")` only (no
> `any` / `all` / `not` (since shipped, see the note below) — multiple `@cfg` annotations on one item AND
> together); CLI flags `--features`, `--no-default-features`,
> `--all-features`; item erasure during type-checking. Implication
> arrays and boolean predicate composition are deferred to v1.1; the
> design below describes the full target.

---

## 1. Motivation

Lyric needs a way to gate compilation of an item — a `func`, a `type`,
an `aspect`, a whole package — on a build-time selector. The two
driving use cases:

1. **Aspects** (`docs/26-aspects.md`) want to ship `Logging`,
   `Tracing`, `Metrics` aspects in one source tree but compile only
   the subset a given build asks for. Without this, every build pays
   the wrapper cost for every aspect, even ones the deployment doesn't
   want.
2. **Platform-specific code** — a future `Std.Process` extern that
   varies between Windows and Unix has no clean way to pick the right
   shim today. Both branches compile and the wrong one wins.

The need is general enough that aspects shouldn't own it. This document
specifies a Cargo-style **feature** mechanism on `lyric.toml` plus a
`@cfg(...)` annotation that gates source items.

### 1.1 Compile-time only — runtime behaviour goes through D046

**Features are a publish-time, compile-time mechanism.**  An item
gated by `@cfg(feature = "X")` is either present in the output DLL
or *physically erased* — there is no runtime branching, no
zero-cost-when-off, just zero IL.

That has a consequence the rest of this doc leans on: **a published
binary cannot have its features toggled by a downstream consumer.**
The library author's `lyric publish` pins the active feature set into
the DLL; consumers see only the items that were active at publish.
Cargo's source-distribution model lets consumers pick features
because the consumer's compiler builds the dependency from source;
Lyric's binary-distribution model (D-progress-077 / 078,
package interfaces) does not have that lever.

If you need behaviour that *does* differ per deployment, **use runtime
config (`docs/25-config-blocks.md`, D046), not features**:

| Need | Wrong tool | Right tool |
|---|---|---|
| "Compile out logging when not deploying with the logging build" | `@cfg` works fine — it's compile-time, library author's call. | — |
| "Toggle log level at deploy time" | `@cfg` (consumer can't toggle a published library) | `config { level: LogLevel = … }` (D046) |
| "Enable tracing in staging, disable in prod" | `--features` on the consumer (only affects the consumer's own package) | `config { tracingEnabled: Bool = false }` (D046) |
| "Pick TLS implementation for a transitive dep" | Cross-package features (Q-features-001 — closed; not Lyric's model) | Library author's call at publish, or library exposes a runtime config block |

Rule of thumb: **`@cfg` answers "is this code in my binary at all?"
D046 answers "given that it's in my binary, what behaviour does it
exhibit at runtime?"**  When in doubt, use D046 — it's strictly more
permissive, and it works across the package boundary.

---

## 2. Manifest schema

A new `[features]` section in `lyric.toml`:

```toml
[package]
name    = "MyApp"
version = "0.1.0"

[features]
default = ["logging"]            # active when no --features is passed
logging = []                     # bare feature, no implications
tracing = ["logging"]            # implies logging
metrics = []
debug   = ["tracing", "metrics"] # umbrella feature
```

### 2.1 Schema rules

- **Feature names** are bare TOML keys: alphanumeric + `_`/`-`,
  case-sensitive. Convention is `lower_snake`.
- **Feature values** are arrays of feature names. Each named feature
  is *implied* — selecting `tracing` selects `logging` automatically.
- **`default`** is a special key naming features that activate when
  the user does not pass `--features` / `--no-default-features`.
  Optional; if absent, no features are on by default.
- **Implications form a DAG.** Cycles error at manifest parse time
  (`F0001: cycle in feature implications: tracing → logging → tracing`).
- **Unknown feature names** in implication arrays error
  (`F0002: feature 'tracinng' referenced by 'debug' is not declared`).

### 2.2 No cross-package features in v1

A package's features are private to that package. Importing
`SomePackage` doesn't let the importer enable `SomePackage`'s features, except that a `[dependencies]` entry may require
features of a dependency built from source (D1655; docs/01 §3.6).
This keeps the dependency graph simple and avoids the Cargo-style
"feature unification across the workspace" tarpit.

If a package wants to expose configurable behaviour to importers, it
should use `docs/25-config-blocks.md` (runtime) or expose explicit
type-level selectors (compile-time).

Cross-package feature plumbing is **closed as out-of-scope** per
Q-features-001: with binary `.dll` distribution there is nothing
for the consumer to toggle, since the library's feature set is
baked at `lyric publish` time.  See §1.1 for the recommended
alternative (D046 runtime config) and Q-features-001 in §8 for
the closure rationale.

### 2.3 Feature resolution for workspace-dependency and single-file builds

§2.2's privacy rule governs *published* dependencies. **Workspace
dependencies** (path deps built from source in the same tree, docs/38) are
compiled by the consumer's build, so each one must resolve its own feature
set. The rule, shipped with #5571 (shared by `lyric build`, `lyric test`,
and the single-file path — all through one `resolveManifestFeatures`):

1. Each dependency starts from **its own** `[features].default` (or its
   full declared table under `--all-features`, which is root-manifest-scoped
   and *not* forwarded to dependencies).
2. The root build's **explicit** `--features` list and
   `--no-default-features` flag are forwarded to every workspace-dependency
   compilation — the root's *resolved* set (which carries the root's own
   defaults) is not.
3. **Target normalization (swap-only):** a *non-explicit* active feature
   named after a different target (`dotnet` / `jvm` / `native`) is removed,
   and — only when such a mismatched platform default was removed — the
   active target's own *declared* feature is swapped in. The swap never
   invents a target feature for a manifest that activates none: a package
   with a deliberately empty default set (a package whose platform
   kernels carry mandatory NuGet/Maven deps) keeps its opt-out on every
   target. An explicitly passed feature is never removed.

The D-N-013 `target.<name>` pseudo-feature is injected per compilation by
every backend bridge, for root and dependency builds alike, independent of
this table-level resolution.

**A single file (D182).** A source file compiled, checked or proved on its
own — `lyric build`/`run`/`test`/`prove <file>` and the language server, on
every target — takes the features of `--manifest` when given (a
`--manifest` that cannot be read is a hard error), otherwise of the nearest
`lyric.toml` with a `[package]` section above it (the path normalized, so
`..` segments are resolved), whether or not that manifest's entries list
the file (`Lyric.Discovery.singleFileSourceBuild`
chooses them for every command), resolved by the rules above. With no
manifest it has none, and `--features` is error `F0049`: there is no
`[features]` table to select from. A `--features` name the manifest's
`[features]` table does not declare is error `F0050` (a manifest with no
table declares none), from `build`, `run`, `test` and `prove`, so a misspelt
feature fails the command instead of building without it.

---

## 3. CLI flags

`lyric build`, `lyric run`, `lyric test`, `lyric prove`, `lyric publish`
all accept:

| Flag | Effect |
|---|---|
| `--features <list>` | Activate the listed features (comma-separated) **in addition to** the manifest's `default`. |
| `--no-default-features` | Suppress the manifest's `default` set. Combine with `--features` to fully control activation. |
| `--all-features` | Activate every feature declared in the manifest (transitively closed). Convenience for `lyric test`. |

Examples:

```sh
lyric build                                    # default=["logging"]
lyric build --features tracing                 # logging + tracing
lyric build --no-default-features              # nothing on
lyric build --no-default-features --features metrics
lyric test --all-features                      # everything on
```

### 3.1 Active feature set

The compiler computes the **active feature set** at build start:

```
active = transitive_closure(
  (default if --no-default-features not set else ∅) ∪ --features
)
```

`--all-features` short-circuits to `transitive_closure(all declared
features)`.

The active set is fixed for the entire build. It is recorded in the
`Lyric.BuildInfo` resource embedded in the output assembly:

```json
{
  "features": ["logging", "tracing"],
  "feature_default": ["logging"],
  "no_default_features": false,
  "all_features": false
}
```

Tooling (`lyric explain`, the LSP, IDE diagnostics) reads this
resource so a user inspecting a built DLL can see which features were
on.

---

## 4. The `@cfg` annotation

Source items gate on the active feature set via `@cfg(...)`:

```lyric
@cfg(feature = "logging")
aspect Logging { ... }

@cfg(any(feature = "logging", feature = "tracing"))
func emitSpan(name: in String): Unit { ... }

@cfg(all(feature = "metrics", not(feature = "debug")))
type MetricRegistry = ...
```

### 4.1 Predicate grammar

```ebnf
cfg-pred  = atom | "all" "(" pred-list ")" | "any" "(" pred-list ")" | "not" "(" cfg-pred ")"
atom      = "feature" "=" string-literal
pred-list = cfg-pred ("," cfg-pred)*
```

Future atom kinds (target, debug-build, etc.) extend `atom` without
breaking the grammar:

```
@cfg(target_os = "linux")               # implemented (D219)
@cfg(debug_assertions)                  # future
```

`feature = "X"` is the only atom in v1, plus `target = "X"` (D-N-013) and `target_os = "X"` (D219: `linux`, `macos`, `windows` or `wasi`, from a native build's triple; never true on dotnet or the JVM). The composites `any(...)`, `all(...)` and `not(...)` are implemented (nested to any depth): a malformed composite (`not` with other than one operand, an empty `any`/`all`, an unknown head) is `F0012` and keeps the item. They are what lets one kernel file be compiled for `dotnet` and `native` and erased on `jvm`: `@cfg(any(feature = "dotnet", feature = "native"))`.

### 4.2 What can be gated

- Top-level items: `func`, `type`, `aspect`, `wire`, `config`, `let` /
  `val` constants, `package`-private and `pub` alike.
- Whole-package gating via `@cfg(...)` on the `package` declaration:
  if the predicate is false, the package is treated as not present in
  the build (importers see "package not found" diagnostics, not
  type-check errors deep inside).
- Whole-file gating via a `@cfg(...)` immediately after a module-doc
  `//!` comment, before the `package` line.
- `test`, `property`, and `fixture` items in a `@test_module` file.  An
  erased `test`/`property` is absent from the `lyric test` run — it gets
  no TAP line and is not counted in the `1..N` plan — rather than being
  reported as skipped (#7481; see `docs/24-test-runner-plan.md` §2.1).

In v1, gating **inside** items (statement-level, expression-level,
field-level) is not supported. If a function body needs to vary, write
two functions and gate each with `@cfg`.

### 4.3 Erasure semantics

When `@cfg(...)` evaluates to false against the active feature set:

- The item is **not lexed past its declaration header.** (Same rule as
  Rust: the body is parsed but not type-checked, so syntactically
  valid garbage compiles; future tightening tracked as Q-features-002.)
- No metadata is emitted (nothing in the package interface, no
  IL).
- Imports referencing the gated item from elsewhere in the same build
  fail at the import site:
  `F0010: 'MyApp.Logging' is gated off by @cfg(feature = "logging")`.
- Imports from another package compiled with different features see
  the item or not based on **that package's** active set, not the
  consumer's. Cross-build mismatches surface as ordinary
  "symbol not found" errors at consumer compile time.

### 4.4 Mutual exclusion

Two items with the same name and disjoint `@cfg` predicates are
allowed and act as a compile-time switch:

```lyric
@cfg(target_os = "linux")
func openConsole(): Result[Handle, IOError] = ...

@cfg(target_os = "windows")
func openConsole(): Result[Handle, IOError] = ...
```

The compiler enforces that **at most one** matches the active set. If
two predicates can both be true under some active set, that's a
compile error (`F0011: overlapping @cfg predicates on item 'X'`).

---

## 5. Diagnostics

| Code | Meaning |
|---|---|
| `F0001` | Cycle in feature implications. |
| `F0002` | Unknown feature referenced in implication array. |
| `F0003` | `--features` names a feature not declared in the manifest. |
| `F0004` | Manifest `default` references an undeclared feature. |
| `F0010` | Import targets an item gated off in the current build. |
| `F0011` | Overlapping `@cfg` predicates on items sharing a name. |
| `F0012` | Malformed `@cfg(...)` predicate syntax. |
| `F0013` | `feature = "X"` references a feature not declared in the manifest. |

`F0013` is the friendliest catch — typos in `@cfg` predicates are
otherwise silent (the predicate just evaluates to false and the item
is erased without warning).

---

## 6. Interaction with other features

- **Contracts.** A gated-off function has no contract obligations on
  its callers because it doesn't exist. A gated-off `requires:` clause
  on an aspect (gated separately from the aspect itself, if we ever
  allow that — currently disallowed) would be an erasure of the
  obligation; that's why this v1 only allows gating whole items.
- **Verifier.** Gated-off items contribute no verification conditions.
  The verifier reads the active feature set from `Lyric.BuildInfo` so
  proofs are reproducible per-build.
- **`lyric publish`.** A published `.dll` is feature-resolved at
  publish time. The published metadata records which features were
  on; downstream consumers cannot toggle them. If a library author
  wants to ship multiple feature combinations, they publish multiple
  artifacts with distinct names.

---

## 7. Out of scope

- **Cross-package feature unification.** A consumer enabling features
  on a dependency.  **Closed** (Q-features-001) — not applicable to
  Lyric's binary distribution model.  See §1.1 for the recommended
  D046 alternative.
- **Per-build override of a published library's features.** Same
  question, same closure.  Use D046 runtime config.
- **Statement-level / expression-level `@cfg`.** Two functions are the
  workaround.
- **Feature flags resolved at runtime.** That's `docs/25-config-blocks.md`'s
  domain; if you want to flip behaviour without recompiling, use a
  config block.
- **Boolean DSL beyond `all` / `any` / `not`.** No XOR, no implication
  operator, no mathematical sets.

---

## 8. Open questions

- **Q-features-001:** ~~Cross-package feature plumbing.~~
  **Closed — not applicable to Lyric's distribution model.**
  Cargo's feature unification works because Cargo distributes
  source via crates.io and the consumer's compiler builds
  dependencies on the consumer's machine with the consumer's
  feature set.  Lyric's binary-distribution model (D-progress-077
  / 078) does not give consumers that lever — published `.dll`s
  pin the library's features at `lyric publish` time.
  Library authors who want consumer-toggleable behaviour should
  use D046 runtime config instead; the §1.1 table makes the
  recommendation explicit.  If a future Lyric ever adds a
  Cargo-style source-distribution path (the `@inline_template`
  precedent in 27 §6.2 is one example for aspects), this
  question may reopen — but that's a different design effort,
  not a "defer until demanded" of this one.
  **Amended by D1655:** a `[dependencies]` entry may name `features` and `define` as a *requirement*. A source
  dependency is built with the features; a published binary is checked against what it recorded, or (native) chosen
  from the variants its publisher built. Selection on a published binary stays closed: the keys never change what a
  published package contains (docs/01 §3.6).

- **Q-features-002:** Body parsing of erased items. Rust accepts
  syntactic-but-not-semantic garbage inside `#[cfg(false)]` items.
  Stricter behaviour (full parse but no type-check) is plausible;
  unclear if worth the test-matrix cost.
- **Q-features-003:** Should the active feature set be visible to
  *running* code (e.g. via `Std.BuildInfo.features`)? Useful for
  diagnostics ("which build of the binary am I looking at?"), but
  conflicts with the "compile-time only" framing. Lean toward "yes,
  read-only, via stdlib".
- **Q-features-004:** Compile-time *value* injection (the substitution
  counterpart to `@cfg`'s erasure) — baking a build-time `String` such as
  the release version or git SHA into a source literal. `@cfg` only
  gates presence/absence; there is no `#[cfg]`-analog for values.
  Sketched in `docs/60-build-defines.md` (`@build_const` annotation +
  `[build.define]` / `--define`, substituted in the `pipeParseAndErase`
  stage beside `applyCfgErasure`); resolves Q-BD-001 – Q-BD-009. Unbacked
  pending a decision-log entry.

- **Q-features-005:** Build *profile* and output *shape* as axes distinct
  from features. When this was filed, `--release` selected a packaging mode
  (Native AOT) rather than an optimization/symbol profile, which left
  `@cfg`-style conditional compilation as the only compile-time build axis
  Lyric exposed. **Resolved** — specced in `docs/63-build-profiles-and-debugger.md` and
  codified in **D132**; band B0 shipped (`--debug`/`--release` profile +
  `--shape portable|standalone|aot`, `[build] profile`/`shape` manifest
  keys, diagnostics `F0040`–`F0044`). The well-known `build_profile`
  define is now sourced from the profile axis rather than from the
  `--release` code path, so it is correct for every profile x shape
  pairing.

---

## 9. References

- Cargo's feature system:
  https://doc.rust-lang.org/cargo/reference/features.html
- Rust's `#[cfg(...)]`:
  https://doc.rust-lang.org/reference/conditional-compilation.html
- D-progress-077 (lyric.toml manifest parser): the existing manifest
  infrastructure this extends.

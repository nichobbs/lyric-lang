# The Package Ecosystem

Lyric's package system sits on top of NuGet — the same registry that serves the broader .NET ecosystem. A Lyric package is a .NET assembly with embedded package interfaces (`Lyric.Interface.<Pkg>` resources) that record the package's public signatures, contracts, and types. `lyric restore` pulls dependencies from NuGet; `lyric publish` pushes your package back. This design means Lyric packages and .NET packages coexist in the same registry and share the same tooling infrastructure.

This chapter walks through the full lifecycle of a Lyric package: writing the manifest, restoring and building with dependencies, understanding what a package interface is and why it matters, annotating your public API with stability guarantees, and using `lyric public-api-diff` to enforce SemVer discipline.

By the end you will have a clear picture of how to take a Lyric project from a blank directory to a versioned, published package that other developers can consume.

## §20.1 `lyric.toml` — the project manifest

Every Lyric project is described by a `lyric.toml` file at its root. Here is a single-package manifest:

```toml
[package]
name    = "MyService"
version = "1.2.0"
authors = ["Alice <alice@example.com>"]
license = "MIT"

[dependencies]
Money   = "^1.0"
Account = "^2.3"
```

The `[package]` fields:

- `name` — the package identifier as it appears on NuGet. Use `UpperCamelCase` by convention.
- `version` — SemVer 2.0.0. The string must be a valid three-part version; pre-release labels (`1.2.0-rc.1`) are allowed.
- `authors` — a list of strings in free-form "Name <email>" format.
- `description`, `license`, `repository` — optional metadata that flows into the published `.nupkg`.
- `targets` — optional list of the backends the package supports, drawn from `"dotnet"`, `"jvm"` and `"native"` (for example `targets = ["jvm"]` for a package that wraps a JVM-only library). Omit it to support every target. Building, testing or running the package for another `--target` fails with `F0054`, and so does building any package that depends on it (directly or through other path and workspace dependencies) with `F0055`. Restored registry and git dependencies are checked too, at any depth (`lyric restore --target` stops with `F0055` as well, before it downloads when nuget.org can answer): a registry package's targets are the `lyric-target-<t>` tags `lyric publish` writes into its `.nuspec`. `lyric search <term> --target jvm` lists only the packages that support the target. An empty, unknown or repeated entry is `F0053`.
- `[dependencies]` — packages required at build and runtime. Versions are NuGet-style constraints.

Version constraints are resolved against the NuGet registry (or a compatible private registry).

A dependency entry can also name what the dependency must be built with:

```toml
[dependencies]
Store = { version = "1.2.0", features = ["tls"], define = { region = "eu" } }
```

These are requirements, the same manifest on every target. A source dependency (`path`, `workspace` or `git`) is built
with the requested features (its `define`s come from its own `[build.define]`). A published one is not rebuilt: a
native build links the published variant built with exactly those settings, and a `.NET` build checks what the
published package records and fails (`B0081`) if it was built without them. Requests from every manifest are unioned;
two values for one define are `B0079`.

### §20.1.1 Multi-package projects (`[project]`)

A Lyric *project* may contain more than one package — useful when an application is large enough that splitting into `MyApp.Core`, `MyApp.Db`, `MyApp.Web` is clearer than one monolith. Add a `[project]` section to the manifest to declare the project name and choose between two output modes (Phase 5 §M5.1 stage 2c.2 addition):

```toml
[package]
name    = "MyApp"
version = "1.0.0"

[project]
name           = "MyApp"
output         = "single"        # "single" (default for new apps)
                                 # | "per-package" (legacy bootstrap shape)
output_assembly = "MyApp.dll"    # only meaningful when output = "single"

[project.packages]
"MyApp.Core" = "src/core"
"MyApp.Db"   = "src/db"
"MyApp.Web"  = "src/web"
```

Output modes:

- **`output = "single"`** — every package in `[project.packages]` compiles into one DLL named `output_assembly` (defaulting to `<name>.dll`); that name is the assembly's identity, so `lyric build -o other.dll` writes the file under another name and leaves the assembly name alone (D1531). The bundled DLL carries one `Lyric.Interface.<Pkg>` resource per package. Cross-package calls within the project skip the interface round-trip and resolve through the in-process symbol table at compile time. Pair with the `internal` visibility tier (chapter 6) to expose symbols across packages within the project without leaking them to downstream consumers.
- **`output = "per-package"`** — every package emits to its own DLL, the legacy shape the bootstrap stdlib uses. Each DLL carries one `Lyric.Interface.<Pkg>` resource describing its own surface.

Every package in `[project.packages]` is type-checked and emitted on every target, whether or not the entry package imports it; a type error in a package nothing imports still fails the build. A package that does not apply to a target says so with a file-level `@cfg(target = "dotnet")` (or `"jvm"`, `"native"`), which leaves it empty on the other targets.

Auto-discovery: when `[project.packages]` is empty, `lyric build` walks the source root for any directory containing `.l` files whose `package <X>` declaration is rooted at the project's `name`.

The `[project]` section is optional; manifests without it use the legacy single-package compilation flow.

## §20.2 Building with a manifest

The four commands you will run on every project:

```sh
lyric restore   # downloads dependencies from the NuGet registry
lyric build --manifest lyric.toml
lyric test
lyric publish   # packs and pushes the package to NuGet
```

`lyric restore` reads `[dependencies]` and `[dev-dependencies]` from your manifest, generates a temporary `.csproj`, and shells out to `dotnet restore`. Transitive resolution populates the standard NuGet cache. Nothing is placed in your source tree.

A workspace or path dependency's `[nuget]` and `[maven]` entries are restored with your own, so an application does not repeat them; when two declarations name different versions, the one nearest to the application wins and `lyric restore` says which it dropped.

`lyric build --manifest lyric.toml` resolves `import <Pkg>` declarations in your source files against the restored packages. For each dependency it reads the embedded package interfaces from the restored DLL and feeds the public surface into the import pipeline — the same pipeline that type-checks local packages. The interface is what matters for compilation; you never need the dependency's source code. An interface must be format 16 or later, so a library built by an older compiler is refused (I0014) until it is rebuilt and republished.

```sh
lyric build --manifest lyric.toml
# output: MyService.dll  MyService.runtimeconfig.json
```

`lyric test` runs every `test` and `property` declaration in `@test_module` packages found under the project root. Dev-dependencies are on the compilation path during test builds.

A library that supports native also publishes prebuilt satellites, one per triple (every supported one, or those in
`[native] publish_triples`), and `lyric publish --verify` checks a published set. Building them needs a `clang` with each
target's back end and `llvm-ar`, not the targets' SDKs; a triple that cannot be built fails the publish with `B0084`,
which names it and shows the `publish_triples` line to set. A library with no `[package] targets` supports native, so
one that cannot be built natively declares `targets` without `"native"`. A `wasm32-wasip1` satellite links into
wasm32 executables and `--shape module` builds, not `--shape component` ones (`B0086`).

`lyric publish` builds a `.nupkg` from your pre-built DLL and uploads it to NuGet. It writes a hand-authored `.nuspec` that attaches the DLL under `lib/net11.0/`, wires up the manifest metadata (`name`, `version`, `authors`, and so on), and forwards `[dependencies]` as `<dependency>` metadata so NuGet records the transitive dependency graph correctly. Those dependencies are pure package metadata — they are never restored at pack time — so publishing an interdependent set of libraries in a single run never blocks on NuGet.org indexing a sibling that was pushed moments earlier. The nuspec is packed via a minimal dependency-free `.csproj` whose implicit restore stays offline.

## §20.3 Package interfaces

Every Lyric compilation produces two artifacts:

- `<name>.dll` — the .NET assembly containing executable IL.
- An embedded `Lyric.Interface.<Pkg>` resource inside that DLL — a binary record of every `pub` declaration: signatures, contracts (`requires`/`ensures`/`invariant`), types, and stability annotations.

The interface is the unit of truth for downstream compilation. When another project imports your package, the compiler reads the interface from your DLL rather than re-parsing your source. This has a practical consequence for incremental builds: a change to a function body that does not touch any `pub` declaration does not invalidate downstream compilation caches. Only a change that modifies the interface — adding, removing, or changing a `pub` signature or contract clause — triggers recompilation of dependents.

You can print the interface of any compiled Lyric package with `lyric interface dump <your.dll>`.

::: sidebar
**Why NuGet?** Lyric packages are .NET assemblies. The NuGet registry already exists, already works, already has tooling (Artifactory, GitHub Packages, Azure Artifacts) that every .NET shop runs. Inventing a parallel registry would mean maintaining two separate distribution systems. The tradeoff is that consuming an arbitrary NuGet package from Lyric code still requires the FFI boundary (Chapter 13) — NuGet doesn't know what a Lyric interface is — but Lyric packages distribute through infrastructure developers already know. The embedded package interface is the Lyric-specific layer on top; it travels inside the `.nupkg` the same way any embedded resource does. See D-progress-030 and D-progress-031 in `docs/10-bootstrap-progress.md` for the full rationale.
:::

## §20.4 SemVer and `lyric public-api-diff`

`lyric public-api-diff` compares the public surface of two built assemblies and reports what changed:

```sh
lyric public-api-diff baseline/Billing-1.2.0.dll bin/Billing.dll
```

The first argument is a DLL you kept from the previous release; the second is the one you are about to ship.

The output lists:

- **Added** — new `pub` declarations (never breaking).
- **Removed** — missing `pub` declarations (breaking for `@stable` items; non-breaking for `@experimental`).
- **Changed** — signature or contract modifications (breaking for `@stable` items; non-breaking for `@experimental`).

The tool exits `0` when nothing breaks, `2` when a declaration that was not `@experimental` was removed or changed (the release needs a major version bump), and `1` for a usage error or an assembly that has no package interface. Run it in CI before any release tag. A bundle built from a multi-package project is compared package by package.

The tool reads the package interfaces embedded in both DLLs, including each declaration's stability annotation, so it doesn't need to check out the old source.

## §20.5 Stability annotations

Two annotations govern the SemVer contract of a `pub` declaration:

```lyric
@stable(since="1.0")
pub func transfer(from: in AccountId, to: in AccountId, amount: in Money): Result[Unit, TransferError] {
    // ...
}

@experimental
pub func bulkTransfer(transfers: in List[TransferRequest]): Result[Unit, TransferError] {
    // ...
}
```

`@stable(since="X.Y")` states that the declaration's API has been stable since version X.Y and is covered by SemVer guarantees going forward. Removing or changing it without a major-version bump is a violation that `lyric public-api-diff` will catch.

`@experimental` signals that the declaration may change or be removed at any time. Dependents can use it but must accept the instability. `lyric public-api-diff` treats removals and signature changes on `@experimental` items as non-breaking.

An unannotated `pub` item is treated as stable for enforcement purposes. Omitting `@experimental` is not a license to break consumers.

The compiler enforces one further rule: a non-experimental `pub` function may not call an `@experimental` item in the same package. This prevents stable API surface from silently depending on code that might disappear. Diagnostic `S0001` is emitted at the call site if you violate this rule.

```
myPackage.l:42:5: error S0001: stable declaration 'transfer' calls experimental declaration 'bulkTransfer'
  note: either annotate 'transfer' as @experimental or promote 'bulkTransfer' to @stable
```

## §20.6 Split-file mode

For teams that want Ada-style API-first discipline, `lyric.toml` supports a `file_layout` setting:

```toml
[project]
name    = "MyService"
version = "1.2.0"
file_layout = "split"   # default: "unified"
```

In split mode, each package is authored as two files:

- `<package>.lspec` — `pub` declarations only (signatures, contracts, doc comments). No implementation bodies.
- `<package>.lbody` — implementation. May not introduce new `pub` declarations.

The compiler treats the pair identically to a single unified file; the split is purely an authoring choice. The benefit is that code review for a split-mode package can separately review the public API (`.lspec`) and the implementation (`.lbody`). The `.lspec` file becomes the artifact that API consumers read, and changes to it receive their own review attention.

The compiler enforces that implementation details — private functions, local bindings, unexported types — are absent from `.lspec` files.

## §20.7 Build features and conditional compilation

Lyric supports a Cargo-style `[features]` section in `lyric.toml` plus a `@cfg(feature = "X")` annotation that gates source items at compile time. A typical service might use it to compile out a logging aspect when shipping a release build:

```toml
# lyric.toml
[features]
default = ["logging"]
logging = []
tracing = []
metrics = []
```

```lyric
// app.l
@cfg(feature = "logging")
pub aspect Logging { … }

@cfg(any(feature = "tracing", feature = "metrics"))
func emitSpan(name: in String): Unit { … }
```

A predicate is a single `feature = "X"` or `target = "X"`, or a composition of them with `any(...)` (at least one holds), `all(...)` (every one holds) and `not(...)`, nested to any depth. Every operand is evaluated, so a typo in one is reported even when another already decides the result. A malformed predicate is error `F0012` and keeps the item rather than silently erasing it. Composition is how one kernel file serves two targets: `@cfg(any(feature = "dotnet", feature = "native"))`.

The CLI flags `--features X,Y`, `--no-default-features`, and `--all-features` on `lyric build` / `run` / `test` / `prove` / `publish` choose the **active feature set** for one build. Items whose `@cfg(...)` predicate is false are physically erased from the output — there is no IL, no metadata, and no runtime branch.

### §20.7.1 Features are publish-time, not consumer-toggleable

This is the most common confusion. **A consumer cannot toggle features on a published dependency.** Lyric distributes packages as binary `.dll` files (§20.4 and the package interface inside it); the library author's `lyric publish` pins the feature set into the DLL once. Consumers see only the items that were active at publish time.

Cargo lets consumers enable features on dependencies because Cargo distributes *source* and rebuilds dependencies on the consumer's machine. Lyric's model is different — and intentionally so, because deterministic binary builds and reproducible deployment are core promises.

If you need a behaviour that varies per deployment, **use runtime config (chapter 21 / D046), not features**:

| Need | Use |
|---|---|
| "Compile out logging when not deploying with the logging build" | `@cfg(feature = "logging")` on the aspect |
| "Toggle log level at deploy time" | `config { level: LogLevel = … }` |
| "Enable tracing in staging, disable in prod" | `config { tracingEnabled: Bool = false }` |
| "Pick TLS implementation for a transitive dep" | Library author's call at publish, or a runtime `config` block |

**Rule of thumb.** `@cfg` answers *"is this code in my binary at all?"* `config { … }` answers *"given that it's in my binary, what behaviour does it exhibit at runtime?"* When in doubt, use `config { … }` — it's strictly more permissive and works across the package boundary.

### §20.7.2 Diagnostics

| Code | Meaning |
|---|---|
| `F0001` | Cycle in feature implications. |
| `F0002` | Unknown feature referenced in implication array. |
| `F0003` | `--features` names a feature not declared in the manifest. |
| `F0010` | Import targets an item gated off in the current build. |
| `F0011` | Overlapping `@cfg` predicates on items sharing a name. |
| `F0012` | Malformed `@cfg(...)` predicate syntax. |
| `F0013` | `feature = "X"` references a feature not declared in the manifest. |

The full design is in `docs/24-build-features.md`.

## §20.8 The registry

Lyric packages live on NuGet at `nuget.org` under their declared `name`. The NuGet package ID is the `name` field from `lyric.toml` verbatim.

Private and internal registries work without any additional configuration, because Artifactory, GitHub Packages, Azure Artifacts, and similar tools all implement the NuGet protocol. Point your NuGet configuration (`nuget.config` or the `NUGET_PACKAGES` environment variable) at the private feed and `lyric restore` / `lyric publish` will use it transparently.

For out-of-tree or offline builds — including CI environments that don't have NuGet access — the `LYRIC_STD_PATH` environment variable points the compiler at a local directory containing the standard library DLLs. Any other restored packages must be in the NuGet cache or on a locally accessible feed.

```sh
export LYRIC_STD_PATH=/opt/lyric/stdlib
lyric build --manifest lyric.toml   # finds std.core, std.io, etc. from LYRIC_STD_PATH
```

## Exercises

1. **Create a manifest and restore**

   Write a `lyric.toml` for a project called `Calculator` with two dependencies: `Std` at `^1.0` and a fictional `MathUtils` at `^0.5`. Run `lyric restore`. What files are created or modified in your working directory? Where does NuGet place the downloaded packages?

2. **Stability annotations and the S0001 diagnostic**

   Declare two functions in the same package: `pub func compute(x: in Int): Int` annotated `@stable(since="1.0")` and `pub func experimentalHelper(x: in Int): Int` annotated `@experimental`. Call `experimentalHelper` from inside `compute`. What error does the compiler produce? Now move the call to a third function that is also `@experimental`. Does the error go away?

3. **`lyric public-api-diff` in practice**

   Build a single-package Lyric library and keep a copy of the DLL as `v1.0.0.dll`. Then remove one `@stable` function and one `@experimental` function, rebuild, and run `lyric public-api-diff v1.0.0.dll <new.dll>`. What does the output report for each removal? What exit code does the tool return, and what version bump does that imply?

4. **Inspecting a package interface**

   Build a small Lyric package with two `pub` functions and one private function. Run `lyric interface dump` on the resulting `.dll`. Is the private function listed? What does each declaration's line record, and what does the header record?

5. **Split-file mode**

   Take an existing single-file Lyric package and convert it to split mode: set `file_layout = "split"` in `lyric.toml` and split the source into a `.lspec` and a `.lbody` file. Does the compiler accept implementation details (private helper functions) in the `.lspec` file? What error do you get if you try? Does the compiled output differ from the unified version?

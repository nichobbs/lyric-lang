# 76. Prebuilt native libraries

_Status: **Specced in D1564; phases N-P0 to N-P4 implemented** (§12; D1570), except that a `--shape plugin` build cannot consume a published library (`B0086`). The owner has
decided that `--target native` consumes prebuilt Lyric libraries instead of
compiling every registry dependency from source, and answered Q-NP-001 to
Q-NP-009 (§11). The user-visible parts are the prebuilt stdlib of §12.3, `lyric build --lto`, and the dependency `features` and `define` keys; every `lyric publish` of a library that supports native publishes its satellites. The phases are §12. Extends docs/70 §9 (package interfaces)
and D-N-001 to D-N-017 (docs/native-plan). Covers the design side of #10262;
part of #8615._

Claims about the current compiler cite the file or decision they were read from.
Statements marked **(guess)** are expectations that the first phase has to
confirm.

## 1. Where native is today

- A native build lowers every package it reaches into one LLVM module and links
  it with `lyric-rt` (`lyric-compiler/lyric/llvm_bridge.l`, `linkAndEmitNative`,
  `linkNativeIr`). Path, workspace and restored git dependencies are compiled
  from their sources. A **registry dependency is an error**
  (`cli/workspace_builder.l` `nativeUnsupportedDeps`, #7833), because
  `lyric publish` packs only the .NET assembly and `lyric.toml`
  (`cli/cli_publish.l` `buildPublishNuspec`). So prebuilt libraries are not only
  a build-time improvement: they are what makes registry packages usable on
  native at all.
- Only functions reachable from the program's own functions are lowered
  (`walkReachableFns`). A function without `pub` outside the main package gets
  LLVM `internal` linkage (`llvm_codegen.l`, `isPub`; `llvm_ir.l`
  `emitFuncDefn`).
- Generics are fully monomorphised (N3.1, `Lyric.Tir.Mono`); interfaces are a
  heap box plus a per-`(record, interface)` constant vtable (D-N-016).
- A native project build writes `<Pkg>.lyri` beside its output
  (`writeNativeInterfaces`) and nothing reads it (D327).
- The bundled stdlib is compiled from `_kernel_native` sources in every build,
  with the type check cached (D301).
- Native-library (C) dependencies already have a per-triple, checksummed,
  restore-time download (D192). This design is about Lyric code.

## 2. The artifact

For each target triple: per package of the library, a static archive of native
object files **and** the same code as LLVM bitcode for cross-library link-time
optimisation, with its `.lyri` and build record (D1570, D1580). A library may be
published in several **variants** (§8.3); each is a complete, self-describing
directory:

```
lyric-native/<variant>/lib<Pkg>.a          native objects
lyric-native/<variant>/lib<Pkg>.lto.a      ThinLTO bitcode
lyric-native/<variant>/<Pkg>.lyri          the package interface
lyric-native/<variant>/<Pkg>.native.toml   the build record, below
```

The archive names are the same on every platform, Windows included.

The tree is the content of one per-triple satellite package (§8.1), so the
triple is in the package name, not in the path.

`<Pkg>.native.toml` is written by the producer and read before anything else. It
is kept outside the interface so that no interface format change is needed for it:

| Field | Purpose |
|---|---|
| `version` | the library's own version |
| `triple`, `min_os` | the triple the objects were built for; on macOS the deployment target |
| `variant` | the variant's name |
| `features`, `define`, `profile`, `release_contracts`, `contracts` | the settings the code was compiled with (§8.3) |
| `native_abi` | the codegen ABI version (§4) |
| `rt_abi` | the `lyric-rt` ABI version (§6) |
| `llvm_major` | the LLVM major that wrote the bitcode (§2.2) |
| `compiler` | `Lyric.Version.VERSION()` and `BUILD_ID()` (diagnostics only) |
| `link_libs` | the C libraries and system libraries the archive needs |
| `depends` | per dependency package: version and the declarations referenced (§4.3) |

Why static, not shared:

- A native Lyric program is one binary (`linkNativeIr`), and `lyric-rt` is a
  static archive with process-wide state (the scheduler queues in
  `lyric_async.c`, thread-local panic recovery in `lyric_rt.c`). Shared
  libraries would need a shared `lyric-rt`, export control and `dllexport` on
  Windows, rpath handling on Linux and macOS, and a deployment story for every
  application. wasm32 has no dynamic loading (`linkAndEmitNative` N0027).
- With `-ffunction-sections -fdata-sections` and `--gc-sections`
  (`-dead_strip` on macOS, `/OPT:REF` on Windows) the binary only keeps what the
  program uses, which replaces the reachability walk for library code.

Position independence: every archive is compiled with `-fPIC` so it can also be
linked into a `--shape plugin` library (D231).

### 2.1 Triples

The triple is the normalised one (`normalizeNativeTriple`), without an OS
version: `x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`,
`x86_64-apple-darwin`, `aarch64-apple-darwin`, `x86_64-pc-windows-msvc` (the only
Windows target, N0025) and `wasm32-wasip1`. A consumer matches its own
normalised triple exactly. One interface per triple is required because
`@cfg(target_os = ...)` erasure changes declarations, and layout and linkage
differ. wasm32 objects are archived with `llvm-ar` and linked by `wasm-ld`;
library functions never become host exports, since `collectWasmExportsOfShaped`
only takes the program's own units.

Cross-compiling: the producer emits LLVM IR and runs `clang -c`, which needs no
sysroot for IR input, so one publishing machine should be able to build every
triple (an N-P0 check, §12).

### 2.2 Bitcode and LTO

- **LTO is opt-in per build**: `--lto`, or `[native] lto = true`. It is off by
  default in both profiles. Without it the consumer links the native objects and
  no LLVM version matters.
- With `--lto` the consumer's own modules are compiled with `-flto=thin`, the
  linker is `lld` (`ld.lld`, `lld-link`, `wasm-ld`), and every prebuilt library
  and the stdlib contribute their `.lto.a` instead of their objects. `lyric-rt`
  stays native objects.
- **Version pinning.** Each compiler release names the LLVM major it writes
  bitcode with, per triple (`llvm_major` in `native.toml`): the Linux CI uses
  clang 18 (`.github/workflows/ci.yml`) and the pinned wasi-sdk 34 ships a later
  clang, so the triples need not agree. `lyric publish` refuses to produce
  bitcode with any other major.
- **A consumer with a different LLVM.** LLVM reads bitcode written by older
  releases, not newer ones. A consumer whose `lld` is older than a library's
  `llvm_major` gets an error under `--lto` naming the library and both versions;
  the same build without `--lto` succeeds. A newer one links normally. Changing
  the pinned major is not an ABI version bump, since the objects do not depend
  on it.
- macOS: Apple's linker reads the bitcode Apple clang writes (§12.1), so
  `--lto` uses the system linker there. `llvm_major` is the upstream LLVM
  major on every host (D1586): Apple numbers its clang itself (Apple clang 17
  is built on LLVM 19), so its versions are mapped before they are recorded or
  compared.
- **Size.** ThinLTO bitcode of six `lyric-rt` C files is 1.1 to 1.5 times their
  `-O2` object size (measured with clang 18). That is a proxy, not Lyric output,
  but it suggests a satellite of roughly 2.1 to 2.5 times the objects alone, per
  variant; N-P3 measures real libraries. nuget.org's package limit is 250 MB,
  which `lyric publish` checks per satellite before pushing anything.

## 3. What the codegen must change to compile a library alone

These are the places where today's code assumes it sees the whole program.

1. **Roots.** A library build lowers every exported declaration and hidden
   export, not only what `main` reaches.
2. **Linkage.** Exported functions, impl methods, protected-type members and
   hidden exports get external linkage with `hidden` visibility (§5). Other
   private functions stay `internal`.
3. **Symbol names.** `irNameFor` appends the arity only when a name is
   overloaded, so adding an overload renames the original symbol. Exported
   symbols must always carry their discriminator. The consumer reads names from
   the interface's linkage table (docs/70 §9.5, format 13), never rebuilds them.
4. **Stdlib and dependency code.** A library archive defines only its own
   packages' symbols. References to `Std.*` and other dependencies stay
   undefined and are satisfied by their archives (§7 explains why this needs a
   prebuilt stdlib). Copying reached stdlib functions into each library is
   rejected: it duplicates module state and needs identical-definition
   guarantees across independently built libraries.
5. **Per-module synthesised symbols.** `lyric_init_module_globals`
   (`synthModuleGlobalFns`) and the public coroutine resume and destroy wrappers
   (`coroWrapperDefine`) are defined once per module, so two archives would
   collide. Initialisers become one per package (named for the package, listed
   in the linkage table, called by `main` in dependency order, keeping today's
   eager start-up semantics); the wrappers become `linkonce_odr` or move into
   one runtime object.
6. **Generic methods on interfaces.** The vtable of an interface with methods
   that have their own type parameters gets one slot per
   `(method, closed type arguments)` found anywhere in the program
   (`NIfaceInfo.genericSlots`, `finishGenericVtables`). A library compiled alone
   cannot know the consumer's instantiations, and the vtable struct layout would
   differ. No interface in the stdlib or the ecosystem libraries declares such a
   method today (checked by search). Recommendation: a prebuilt interface of
   this kind is a build error that names it, until a separate-compilation
   dispatch is designed (Q-NP-007).

## 4. ABI across the boundary

### 4.1 What is fixed and what is versioned

Two integers, both checked for equality: `rt_abi` (the C runtime) and
`native_abi` (what the code generator does). Neither is tied to the compiler
version, so a compiler release that changes neither keeps published libraries
usable. They are recorded per variant, in each `native.toml` and again in the
main package's satellite index (§8.1), so a variant built with an older
compiler is detected on its own.

| Item | Owner | Notes |
|---|---|---|
| Object header `{i32 rc, i32 weak, dtor}` | `rt_abi` | `_Static_assert`ed in `lyric_rt.h` |
| `LyricString`, List and Map layouts, weak references, tasks | `rt_abi` | opaque to generated code except through runtime calls and the header |
| Retain and release convention (docs/native-plan/04, Rules 1-7) | `native_abi` | a change of who releases leaks or double-frees silently |
| Record and union layout, inline unions, by-value records (D157, docs/67 §4.2) | `native_abi` | the consumer computes layouts from the interface with the same algorithm; opaque types need their layout in the interface (§8) |
| Destructors | none | release goes through the header's `dtor`, so a consumer frees a library object without naming a symbol; each module emits its own `internal` destructors |
| Closures `{rc, weak, dtor, fnptr}`, C calling convention | `native_abi` | the only `fastcc` functions are coroutine frame internals, reached through the wrappers of §3 item 5 |
| Interface box and vtable slot order | `native_abi` | slot order is declaration order, then generic-method slots (§3 item 6), then one equality slot (D1647); adding the latter took `native_abi` to 2 |
| Protected types | `native_abi` | the consumer may construct one (it emits the allocation and mutex setup); entries are called by symbol |
| Async | `rt_abi` | an async function returns a `LyricTask*`; the coroutine frame stays private to the object that defines it |
| Panics | none | no unwinding (D-N-003); `lyric_guarded_call` recovery crosses library frames with `longjmp`, on Windows x64 too (§12.1) |
| Panic locations | none | the file field is the package name (`panicFile = ctx.mainPkg`), so no source paths are embedded |
| Contracts | behaviour | compiled into the library with its `contracts` setting; a library also exports its caller-side entry points (docs/70 §10.2, D1687), which consumers call only when the interface records them. Additive: not a `native_abi` bump |
| Generics | behaviour | carried TIR bodies are specialised in the consumer (`Pipeline.pipeCarriedProvider`, D1208, D1232). Instances are `internal` to each module, so a library and its consumer may both hold `Box[Int]`; no runtime type identity was found in the native lowering that would tell them apart. T0243 (D1553) does not apply to native, which always lays out each instance itself |

Every change to an item above must bump the version. A test pins the layouts and
conventions of a small library by linking an archive built from a checked-in
`.ll` snapshot, so an accidental change fails CI **(proposal)**.

### 4.2 What a mismatch does

| Mismatch | Result |
|---|---|
| `rt_abi` or `native_abi` differs | error before linking, naming the package, both versions and the fix (republish, or use a matching compiler) |
| interface format too new or too old | the codec's existing error (`iface_codec.l`, "unsupported interface format version") |
| interface does not match its self-hash | I0013 (D1558) |
| dependency drift (§4.3) | error |
| no satellite for the consumer's triple | error naming the package and the published triples |
| no variant matches the consumer's features, defines, overflow or contract mode | error naming the setting and the published variants (§8.3) |
| `--lto` with a `lld` older than a library's `llvm_major` | error (§2.2) |
| satellite missing or content hash mismatch | error (§8.2) |

As a backstop against a skipped check, every object also references a symbol
that only a matching runtime defines (`lyric_rt_abi_v<N>`), so a stale
combination fails at link time rather than at run time.

### 4.3 Dependency drift

W0044 (`restored_against.l`, #10307) warns when a dependency's public
surface differs from the one a library was built against. On dotnet and the JVM
a real incompatibility then fails loudly (`MissingMethodException`,
`NoSuchMethodError`). On native it does not: symbols carry no types, and layouts
are compiled in, so a changed field or signature is silent memory corruption.
Native therefore needs a hard check.

Recommendation: `depends` in `native.toml` records, for each declaration the
library's code references from a dependency (including hidden exports and type
layouts), a hash of that declaration's native-relevant detail. The consumer
build compares each with the restored dependency and fails on any difference.
Adding a declaration to a library does not break the libraries built against its
previous version; changing or removing a referenced one does.

## 5. Hidden exports (#10262)

A hidden export (docs/70 §9.4, D1176) is a symbol with external linkage and
`hidden` visibility: reachable by the static link, never re-exported from a
plugin or shared object built from it. A generic hidden export is carried as a
body and specialised in the consumer; a non-generic one is called by the symbol
in the linkage table, with flag `ifLinkHidden`.

It is unreachable from user code because the resolver never binds a name to an
`IfHidden` declaration. As with `[LyricHidden]` and `ACC_SYNTHETIC`, this is a
language rule, not a security boundary: C code linked into the same binary can
name the symbol.

The native bridge passes `hiddenEmitted = true` to `pipeCarriedProvider` once
it emits these symbols. #10262 needs no work beyond N-P0 and N-P1.

## 6. `lyric-rt` coupling

`lyric_rt.h` has no version today. Add `LYRIC_RT_ABI` there, define the
matching `lyric_rt_abi_v<N>` symbol in the runtime, and bump it for any change
to a layout, a runtime entry point's signature or its ownership rule. The
consumer always links the runtime of its own compiler; libraries never carry
one. Adding a runtime function does not bump the version; a library that needs a
newer one fails to link, and `native.toml`'s `compiler` field names what to
upgrade to.

## 7. The standard library

**Every compiler release ships `Lyric.Stdlib` prebuilt for every supported
triple** (Q-NP-006), as `.NET` and JVM ship theirs (D1551, D1559), laid out as
§2 with objects and bitcode.

It is a requirement rather than an optimisation: a prebuilt library's references
into `Std.*` need one definition of each symbol and of each piece of module
state, and compiling the stdlib per program from source with reachability
pruning cannot supply the symbols a library references.

- There is one variant per triple. The stdlib has no features or defines, its
  arithmetic always wraps (D163) and its contracts are never elided (D297), so
  no consumer setting changes it.
- It is built with every public and `internal` symbol exported, then stripped
  per program by section garbage collection.
- The native consumer reads `Std.*` through interfaces (docs/70 phase 5c). The
  D301 check cache then has nothing to cache and is deleted, as its own header
  anticipates.
- Release size grows by objects plus bitcode for six triples; N-P2 measures it.
- Build time: the stdlib's codegen and `clang` time disappears from every
  build. The size of the gain is not measured; D301's figures (2.2 to 2.7 s for
  small programs with a warm check cache) are totals. N-P2 records before and
  after.
- A build with sources reachable (the development tree) keeps compiling the
  stdlib from source, as dotnet and JVM do; a from-source stdlib and prebuilt
  third-party libraries cannot be mixed unless the drift check of §4.3 passes.

## 8. Distribution, restore and publish

### 8.1 Package set

A library that supports native (D603) is published as a main package and **one
satellite NuGet package per triple** (Q-NP-002). Maven is not involved.

- **Naming.** `<PackageId>.lyric-native.<triple>`, at exactly the main package's
  version. NuGet IDs are at most 100 characters and the longest suffix is 39, so
  `lyric publish` refuses a native library whose ID is longer than 61, and
  refuses any ordinary package whose ID contains `.lyric-native.` (B0071,
  D1581). A satellite over the 250 MB package limit is B0072.
- **Satellite content.** Only the `lyric-native/` tree of §2. It has no `lib/`
  folder and no NuGet dependencies, and it is tagged `lyric-native-satellite` so
  `lyric search` leaves it out. It is **not** a NuGet dependency of the main
  package, or .NET consumers would download every triple.
- **Main package.** Unchanged (the .NET assembly), plus
  `lyric-native/satellites.toml`, the index of the set, and
  `lyric-native/lyric.toml`, the library's manifest (its features and
  `[native.libs]`). A package whose only
  target is native has no `lib/` assembly:

  ```
  format = 1
  [[satellite]]
  triple = "x86_64-unknown-linux-gnu"
  content_sha512 = "..."
  [[satellite.variant]]
  name = "debug"          # settings, native_abi, rt_abi, llvm_major
  ```

  `content_sha512` is computed over the sorted `(path, SHA-512)` list of the
  satellite's `lyric-native/` files, not over the `.nupkg`: nuget.org adds a
  repository signature, which changes the package bytes. D1581 fixes the byte
  form.
- **Triples.** All supported triples by default, narrowed by
  `[native] publish_triples` (Q-NP-009). The supported ones are those of §2.1; a `wasm32-wasip1` satellite is linked
  into wasm32 executables and `module` and `component` builds (§12.4). A triple that cannot be built does not stop the publish at once:
  every triple is tried, and then `B0084` names each that failed, what it needs (a `clang` with its back end and
  `llvm-ar`; only objects are compiled, so no target SDK) and the `publish_triples` line that keeps the rest.
  Nothing is pushed. Any triple or variant that fails to
  build fails the publish before anything is pushed.

### 8.2 Publishing and restoring a set

NuGet has no multi-package transaction, so the **main package is the commit
point**: nothing refers to a satellite until the main package's index does.

`lyric publish`:

1. builds every triple and variant, packs the whole set into the output
   directory, and checks sizes;
2. pushes the satellites, keeping the packed files so that a rerun pushes the
   same bytes (`--skip-duplicate`);
3. downloads each satellite back from the feed (waiting for indexing, with a
   timeout) and compares its content hash with the index;
4. pushes the main package.

Step 3 waits up to `LYRIC_PUBLISH_VERIFY_TIMEOUT` seconds (default 900, `B0083`), downloading into a folder of its
own so nothing cached stands in for the feed. A failure before step 4 leaves satellites nothing points at. If a rerun cannot
reproduce an already-published satellite's content (the staged files are gone
and the build is not byte-identical), step 3 fails and the publisher bumps the
version; NuGet versions are immutable. A published set can later be checked with
`lyric publish --verify`.

`lyric restore`, for each registry dependency of a native build, one declared by a
path or workspace dependency included (the project's own declaration of a package
chooses its version; otherwise two versions are `B0076`):

1. reads `satellites.toml` from the main package. A package whose `targets`
   include native but has no index is an error;
2. downloads **every** listed satellite at that version, and refuses the
   dependency if any cannot be had (a partial set: deleted, unlisted without
   content, or a feed mirror that copied only part);
3. refuses a library that publishes no satellite for a triple the project
   builds (the host, `[native].triple`, and `--triple`, as `restoreTriples`
   does for C prebuilts), and any downloaded satellite whose content hash
   differs from the index;
4. writes the lock only if all of that succeeded.

A build for a triple that was not restored says to run
`lyric restore --triple <t>`. The `[native.libs]` and `extra_libs` declarations
of the main package's `lyric.toml` are collected for registry dependencies, as
`collectDepNativeLibs` does for local ones today, so C libraries travel
transitively.

**Lock file.** The main package keeps its `.nupkg` SHA-512. Its entry gains one
record per satellite in the index, `{ triple, content_sha512 }`, for **every**
published triple, copied from the index, so `lyric.lock` is the same whichever
machine wrote it (the rule of #8836). Each downloaded satellite is checked
against the locked hash, and `--locked` fails on any difference. This is a lock
format version bump.

### 8.3 Variants

A publisher declares the settings combinations they build (Q-NP-005):

```toml
[native.variants.tls]
features          = ["tls"]     # added to the defaults
default_features  = true
define            = { region = "eu" }
profile           = "release"   # "debug" (default) or "release"
release_contracts = "full"      # release only
contracts         = true
```

- **Declared variants (as built).** `lyric publish` builds each
  `[native.variants.<name>]` table beside `debug` and `release`, and the index
  records its settings (`features`, `default_features`, `define`,
  `release_contracts`, `contracts`, written when they differ from the defaults).
  A consumer build selects the variant whose settings are exactly the ones a
  source build would give the dependency (`B0077` when none is), including the
  `features` and `define` its manifests ask of it (D1655). Of several variants
  built alike, the first by name is taken.
- **Implicit variants.** `debug` and `release` (default features, no defines)
  always exist. The default profile is `debug` (`readBuildProfileFromSection`),
  so publishing only one of them would break half of all consumer builds.
- **Names** match `[a-z0-9-]{1,32}`; `debug` and `release` are reserved.
- **Cap.** At most 8 variants per package, the two implicit ones included, each
  built for every published triple. The 250 MB satellite limit applies too.
- **What selects one.** The consumer computes, for each prebuilt dependency,
  the settings a source build would give it, and takes the variant whose
  settings are exactly equal:

  | Setting | Value for a dependency |
  |---|---|
  | features | its defaults (unless `--no-default-features`), plus the root's `--features` it declares, target-normalised (as `collectDepPackageFeatures` does), plus any it is asked for by dependents |
  | define | only what a dependent asks for; a root's `--define` does not reach dependencies (docs/60 §7) |
  | overflow and contracts | the consumer's profile, `release_contracts` and `[contracts]` |

  Asking is new manifest surface on a dependency entry:
  `"X" = { version = "1.0", features = ["tls"], define = { region = "eu" } }`.
  Requests from all dependents are unioned (conflicting define values are an
  error), and a program links one variant of each package.
- **No match** is an error naming the setting that no variant has, and listing
  the published variants.
- The drift check of §4.3 runs against the variant actually chosen, so a
  library built against one variant of a dependency links against another only
  if the declarations it references are the same in both.

### 8.4 Other dependencies

Path, workspace and git dependencies compile from source into the program
(Q-NP-008), with the settings above.

## 9. Requirements on the package interface

For the session that owns the format (nothing here is edited by this design):

1. Native layout of opaque types and whether each is a by-value record
   (D157). Format 15 records every opaque type's fields (D1566).
2. Linkage table rows for target `native` (the format 13 fields are enough:
   empty owner, symbol, ABI tag) for functions, impl methods, protected-type
   members, hidden exports, module `val` accessors and the per-package
   initialiser. Impl methods and initialisers need keys.
3. The producer must carry every interface default-method body (today it
   carries only generic ones, so older artifacts lack the others): a
   consumer's `impl` needs code to put in the slot and native has no runtime
   default dispatch.
4. The interface records nothing triple-independent that native would have to
   re-derive: `targets`, `builtAgainst` and the self-hash are reused as is.

## 10. Sanitizers, debug information, reproducibility

- **AddressSanitizer.** A sanitized program links uninstrumented prebuilt
  objects, so errors inside library code are not detected (ASan permits the
  mix). Publishing instrumented variants is not proposed. On Windows the
  program links `lyric_rt_md.lib` (D213); whether objects compiled for the
  static CRT link cleanly there must be tested **(guess: they do, since the
  objects come from IR with no CRT directive)**. The stdlib can ship a second,
  instrumented archive if the runtime tests need it.
- **Debug information.** Native emits none today (docs/63). When band B4 adds
  `-g`, published archives carry line tables with paths relative to the package
  root.
- **Reproducibility.** The bootstrap byte-compare is unaffected: stage
  comparisons cover compiler assemblies. For native artifacts, `.lyri` is
  already deterministic; archives are written with `llvm-ar` in deterministic
  mode, and each `.ll` is compiled under a stable relative file name so object
  files do not record a temporary path **(guess: clang records the input name)**.
  A republish is only guaranteed to reproduce a satellite from the staged files
  (§8.2).
  Byte identity is only expected for the same clang version.

## 11. Resolved questions

The owner's answers, recorded in D1564.

| Id | Question | Answer |
|---|---|---|
| Q-NP-001 | What is the artifact? | static archive of native objects per triple, **plus** LLVM bitcode for cross-library LTO, from the start (§2) |
| Q-NP-002 | How is it distributed? | one satellite NuGet package per triple (§8.1) |
| Q-NP-003 | What must match between library and consumer compiler? | `native_abi` and `rt_abi` integers (§4) |
| Q-NP-004 | A dependency changed after a library was built | build error if a referenced declaration differs (§4.3) |
| Q-NP-005 | Features, defines, overflow, contract mode | publisher-declared variants; no match is an error (§8.3) |
| Q-NP-006 | Prebuilt stdlib | every supported triple in each compiler release (§7) |
| Q-NP-007 | Generic interface methods across a library | build error until a real case needs it (§3) |
| Q-NP-008 | Path, workspace, git dependencies | from source (§8.4) |
| Q-NP-009 | Triples `lyric publish` builds | all supported, narrowable with `[native] publish_triples` (§8.1) |

## 12. Phases

Each phase is one shippable slice. New diagnostic codes are allocated when
implemented.

- **N-P0: separate compilation.** §3, the runtime version of §6, and the native
  linkage table writer. An internal switch builds a path dependency to an
  archive and links the program against it (the consumer still reads the
  source). It also settles the unverified points this design rests on:
  cross-compiling every triple with no sysroot, `longjmp` recovery through
  library frames on Windows, clang recording the input file name in objects,
  and which linkers read the bitcode (macOS first). Test:
  `scripts/ci/native-prebuilt-link-e2e.sh` builds fixtures with generics,
  interfaces, protected types, async, module values and two libraries sharing a
  third, from source, as objects and with `--lto`, and compares output; one leg
  runs under AddressSanitizer with everything instrumented.
- **N-P1: consume from the interface.** The native checker and code generator
  read a dependency from `.lyri` plus archive, specialise carried bodies with
  `hiddenEmitted`, and enforce §4.2 and §4.3. Test: the same script with the
  library sources deleted; native legs of `private-helper-carry-e2e.sh` and
  `linkage-restored-e2e.sh`, including a negative case for each mismatch.
  Closes #10262.
- **N-P2: prebuilt stdlib** (with docs/70 phase 5c). Test: a release-layout
  native build with no stdlib source; build times and release size recorded.
- **N-P3: registry, host triple.** Satellites, the index, publish and restore,
  the lock records, variants and dependency-entry requests, `--lto` against a
  restored library. Test: `scripts/ci/native-registry-e2e.sh` publishes to a
  local feed, restores and runs a consumer in both profiles and with a declared
  variant, then removes a satellite and alters one and expects each refusal.
  Records real satellite sizes.
- **N-P4: every triple.** Cross-compiled publish; consumers on Linux, macOS,
  Windows and wasm32-wasi (module and component shapes, §12.4).
- **Later:** debug information (with docs/63 B4), caller-side contract entry
  points.

### 12.1 N-P0 as built

Internal switch: `LYRIC_NATIVE_PREBUILT=objects` or `lto`
(`LYRIC_NATIVE_PREBUILT_ASAN=1` instruments every object). Each dependency
*package* gets its own archive. Ordinary builds are unchanged: the arity in
symbol names, the per-package initialisers and the `weak_odr` wrappers apply to
separately compiled builds only. Every non-generic function carries the arity,
member functions included. A protected type's lock wrappers are the exception:
each object defines its own `internal` copy, so their names are not exported
(the exported symbol is the `__inner` body, which does carry it). The coroutine
wrappers are `weak_odr`, not
`linkonce_odr`, so an object that only the runtime calls into still defines
them. §3 item 2's hidden exports come from the library's interface.

The unverified points (clang 18, Linux):

| Point | Result |
|---|---|
| Every triple with no sysroot | The library IR of all six triples compiles with `clang -c`. Windows needed `-fPIC` dropped. |
| clang recording the input name | Objects record the file's base name only. Archives built in different directories are byte-identical. |
| Linkers that read the ThinLTO bitcode | On Linux `lld`, and `bfd` and `gold` with LLVMgold, all link it. On macOS Apple's linker links it (#10340, checked on macOS 26 with Apple clang 21, arm64): the `lto` leg of `native-prebuilt-link-e2e.sh` prints what the from-source build prints, without `lld`. Two fixes were needed: the program link no longer passes `-fuse-ld=lld` on macOS (Xcode has no `lld`), and a library archive is written with `libtool -static -D` when `llvm-ar` is missing, which it is under Xcode. |
| `longjmp` recovery through library frames on Windows | It works (#10341, `native-prebuilt-panic-e2e.sh`, `x86_64-pc-windows-msvc` with the MSVC CRT and clang and `lld-link` 20.1.8): `runGuarded` recovers a panic raised in an `objects` or `lto` archive, the locks the library frames held are free for another thread, and the output is that of the from-source build. The archives link with `lld-link`. macOS and Linux run the same test. |

### 12.2 N-P1 as built

Internal switch: `LYRIC_NATIVE_PREBUILT_DIR=<dir>`. A dependency package with a
`<Pkg>.lyri` in that directory is not read from source; it is taken from
`<Pkg>.lyri`, `lib<Pkg>.a` and `<Pkg>.native.toml` (D1570). The directory is what
`LYRIC_NATIVE_PREBUILT=objects` or `lto` leaves in `<out>.prebuilt/`, so the two
switches together stand in for publish and restore until N-P3.

The consumer builds, from the interface alone:

- the checker's view (`pipeRestoredCheckerItems`);
- declaration-only units: types, interfaces, the signatures of the functions the
  archive defines (hidden ones included), and `impl` blocks. The interface lists
  an `impl` member only where it has a parameter default, so the other members
  are restored from the interface's methods where the linkage table names them;
- module values: a literal is inlined, anything else reads the archive's accessor,
  and `main` calls the archive's `<Pkg>.__lyric_init`;
- generic functions, specialised from their carried bodies (`pipeCarriedProvider`).

The producer side gained: a function for every default method of an exported
interface (a library cannot know which a consumer inherits), and the build record.

Checks before anything is compiled (§4.2, §4.3):

| Code | Refusal |
|---|---|
| B0067 | `rt_abi` or `native_abi` differs from this compiler's |
| B0068 | a declaration of a dependency the library was compiled against is missing or changed, or the dependency is neither prebuilt nor built from source in this build |
| B0069 | the record, interface or archive is missing or unreadable, the interface or archive is not the one the record was written with (SHA-256), or the interface names no symbol for something the program refers to |

A drifted declaration is compared by the hash of its top-level declaration and of
the dependency types it names; contracts, bodies and default values are not
hashed, since a binary does not depend on them.

Two differences from a source build follow from the archive holding the whole
package. Every module value of a prebuilt package is initialised at start-up,
including one nothing reads (a source build lowers only what is reachable). Items
built from an interface keep an interface's methods in declaration order, since a
native vtable numbers its slots by it.

A dependency a prebuilt library was compiled against may instead be built from
source (a path, workspace or git override, #10357). Its interface is compared as
soon as it is built, before anything is compiled against it, and then all of the
package is lowered, with a function for each default method of its exported
interfaces, so the archive finds every symbol its record was checked against. The
start-up initialisers of prebuilt and source packages run in one dependency
order.

A library is built into the per-package archive set of §2 with the internal switch
`LYRIC_NATIVE_LIBRARY_DIR=<dir>` (N-P3, first slice): `lib<Pkg>.a`, `lib<Pkg>.lto.a`, `<Pkg>.lyri` and
`<Pkg>.native.toml` for each of the project's own packages, its dependencies compiled beside them and not kept. A
consumer links the objects unless the record has bitcode only. `lyric publish` builds, packs and pushes a satellite per published triple and the
index for every library that supports native; it downloads each satellite back to check it before the main package (§8.2 step 3), and `lyric publish --verify` checks a published set.
`lyric restore` records every published satellite in `lyric.lock` (lock format
version 2, D1582) and, for a native or targetless restore, downloads and checks
the ones the project's triples need (B0073 unreadable index, B0074 missing
satellite, B0075 content mismatch). Step 2 is done by downloading every listed
satellite, and verifying each, with the same sources and credentials as the
dependencies themselves; a partial set is B0085 (D1656). `lyric build
--target native` of an executable links the restored satellite of the target
triple in the implicit variant of its profile, verified against the lock
(B0074 to B0077); `lyric restore` follows a library's own dependencies and takes
`--triple`. `lyric test` links the `debug` variant. A library may itself depend on published ones, whose interfaces its build reads and whose used declarations its record hashes (§4.3).
`lyric build --lto` (or `[native] lto = true`, wasm32 command modules included; `--shape` builds take no `--lto`) links the bitcode archives of the libraries and the standard library, `B0078` when a library has none or its LLVM is newer than the local clang. Features and defines requested on a dependency entry take part in choosing the variant (D1655).

The record names the library's own `version` and, on each `[[depends]]` entry, the version of the dependency it was
compiled against; `B0068` names that version and, when the build knows it, the one the build has.

CI publishes a library on Linux x86-64 with `scripts/ci/native-satellite-cross-e2e.sh` and links and runs it on macOS
arm64, Linux arm64 and Windows.

### 12.3 N-P2 as built

`lyric --internal-native-stdlib <dir> [--triple <t>]` (not user-facing;
`scripts/stage-native-stdlib.sh` wraps it) compiles the standard library's
sources into `<dir>/<triple>/`: `libLyric.Stdlib.a` with one object per package,
its ThinLTO bitcode twin `libLyric.Stdlib.lto.a`, and a `<Pkg>.lyri` and
`<Pkg>.native.toml` per package. It runs one front end and code generation over
all packages and splits the module into objects, so generic instances and
literals are copied into each object that uses them.

A release archive carries one set per supported triple, `wasm32-wasip1` included (Q-NP-006, D1583), all built by the
archive's own compiler and its host's clang (Apple clang has no WebAssembly backend, so a macOS release uses
Homebrew's `llvm@23`, the LLVM of the pinned wasi-sdk, for that one set). A native build uses the set in `lib/native-std/` beside the compiler (or in
`LYRIC_NATIVE_STDLIB_DIR`) through the N-P1 path: the checker reads `Std.*` from
the interfaces, generics are specialised from carried bodies, and only the
program's import closure is loaded and initialised. Setting `LYRIC_STD_PATH`
compiles the stdlib from source instead, as do shaped
(`--shape`) builds and any triple with no set. A set that is incomplete, or was
written by another compiler, is `B0070`. Each record holds the SHA-256 of both
archives (`archive_sha256`, `lto_archive_sha256`), and the one a build links
must match, or the build is `B0070` too.

The directory `<triple>` is the triple without the spellings that differ
between hosts of one platform: `x86_64-unknown-linux-gnu` for any Linux vendor,
`arm64-apple-darwin` for any macOS version. Release archives are staged by
`scripts/ci/release-stage-native-stdlib.sh` (`publish.yml`, `windows-build.yml`):
each carries the set for its own platform, built by its own compiler (the
linux-arm64 one by a linux-x64 compiler of the same sources), and the macOS sets
target 11.0 (arm64) and 10.15 (x86-64). The NuGet global tool package ships none.

Where this differs from §7:

- **Source-only packages.** A generic whose `requires:` or `ensures:` clauses
  the interface cannot record whole cannot be specialised by a consumer. The
  record of such a package says `source_only`, and a program whose import
  closure reaches it compiles the whole standard library from source. No
  standard library package is `source_only` (`Std.Buffer` was until #10368, and
  `native-stdlib-prebuilt-e2e.sh` checks it).
- **Scope.** Every release archive carries a set for each supported triple; shaped builds still compile from source,
  so releases keep `lib/std/`.
- **Unbuildable packages.** The .NET-only kernels and what wraps them
  (`Std.Format`, `Std.FormatHost`, `Std.Regex`, `Std.RegexSafe`,
  `Std.RegexHost`, `Std.UnicodeHost`) are not in the set. A source build only
  lowers them if a program reaches them, which then fails.
- **Unlowerable functions.** A function native cannot lower (`try`/`catch`,
  for one), or one that reaches such a function, is a panicking stub in the
  archive and listed as `unavailable` in the record. A program that refers to
  it fails to build with `N0007`, as a source build does.
- **Mode check.** Only the `_kernel_native` files skip it, being the audited FFI
  boundary; a source build mode-checks no bundled stdlib file at all.
- The D301 check cache is unused on this path. It still serves source builds.

### 12.4 wasm shapes as built

A `--shape module` build links published libraries (D1718). It takes the path of §12.2, with the prebuilt
`wasm32-wasip1` standard library when there is one; a module reaching a package with a browser-host kernel twin
(`Std.HttpHost`) compiles the standard library from source instead. Export collection takes only the program's own
packages, as before.

Host imports a library declares with `@wasmImport` are listed in its record (`wasm_imports`). The consumer declares them
as the archive does, and the glue, `.d.ts` and NPM table list those the linked module imports: the link drops library
code nothing calls. An executable whose linked module still imports one is `N0015`. A library's `[npm]` rows, read from
the manifest its main package carries, install with the project's own, which win; two libraries asking for different
ranges of a package the project does not declare is `B0087`.

Prebuilt packages' `<Pkg>.__lyric_init` run from the same ordered initialiser as in an executable. A reactor has no
`main` to run it unless the module declares one; module values then initialise on first read, as in a source build.

A `--shape component` build links them the same way (D1719). For each host import a library's record lists, the
generated C file defines the symbol the archive calls (`wasmimport.<module>.<name>`) and lowers it through the canonical
ABI; `promise` imports become `async func` WIT imports whose wrappers finish the host task with the result. The export
shim generator reads the library's public types from its interface, so a library record may appear in an export.


# 76. Prebuilt native libraries

_Status: **Unbacked sketch.** The owner has decided that `--target native`
should consume prebuilt Lyric libraries instead of compiling every dependency
from source (which is what D327 and D1551 item 4 describe today). This document
is the design for that; nothing here is implemented and no decision record backs
the choices until the questions in §11 are answered. Extends docs/70 §9
(package interfaces) and D-N-001 to D-N-017 (docs/native-plan). Closes the
design side of #10262; part of #8615._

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

**Recommendation: one static archive per target triple, holding ordinary native
object files, with one `.lyri` per package beside it.**

```
lyric-native/<triple>/lib<Name>.a        (<Name>.lib on Windows)
lyric-native/<triple>/<Pkg>.lyri         one per package
lyric-native/<triple>/native.toml        the build record, below
```

`native.toml` is written by the producer and read before anything else. It is
kept outside the interface so that no interface format change is needed for it:

| Field | Purpose |
|---|---|
| `triple`, `min_os` | the triple the objects were built for; on macOS the deployment target |
| `native_abi` | the codegen ABI version (§4) |
| `rt_abi` | the `lyric-rt` ABI version (§6) |
| `compiler` | `Lyric.Version.VERSION()` and `BUILD_ID()` (diagnostics only) |
| `features`, `defines`, `overflow`, `contracts` | the settings the code was compiled with |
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

Why native objects, not LLVM bitcode: bitcode is only readable by a clang at
least as new as the producer's, and the consumer's clang is whatever is
installed. Cross-library inlining is lost for non-generic functions; generics
are still specialised and optimised in the consumer. An opt-in bitcode variant
for LTO can be added later without changing anything else.

Position independence: every archive is compiled with `-fPIC` so it can also be
linked into a `--shape plugin` library (D231).

Triples: the directory name is the normalised triple
(`normalizeNativeTriple`), without an OS version:
`x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`,
`x86_64-apple-darwin`, `aarch64-apple-darwin`, `x86_64-pc-windows-msvc` (the only
Windows target, N0025) and `wasm32-wasip1`. A consumer matches its own
normalised triple exactly. One interface per triple is required because
`@cfg(target_os = ...)` erasure changes declarations, and layout and linkage
differ. wasm32 objects are archived with `llvm-ar` and linked by `wasm-ld`;
library functions never become host exports, since `collectWasmExportsOfShaped`
only takes the program's own units.

Cross-compiling: the producer emits LLVM IR and runs `clang -c`, which needs no
sysroot for IR input, so one publishing machine should be able to build every
triple **(guess; N-P4 confirms it, Windows and macOS first)**.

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
usable.

| Item | Owner | Notes |
|---|---|---|
| Object header `{i32 rc, i32 weak, dtor}` | `rt_abi` | `_Static_assert`ed in `lyric_rt.h` |
| `LyricString`, List and Map layouts, weak references, tasks | `rt_abi` | opaque to generated code except through runtime calls and the header |
| Retain and release convention (docs/native-plan/04, Rules 1-7) | `native_abi` | a change of who releases leaks or double-frees silently |
| Record and union layout, inline unions, by-value records (D157, docs/67 §4.2) | `native_abi` | the consumer computes layouts from the interface with the same algorithm; opaque types need their layout in the interface (§8) |
| Destructors | none | release goes through the header's `dtor`, so a consumer frees a library object without naming a symbol; each module emits its own `internal` destructors |
| Closures `{rc, weak, dtor, fnptr}`, C calling convention | `native_abi` | the only `fastcc` functions are coroutine frame internals, reached through the wrappers of §3 item 5 |
| Interface box and vtable slot order | `native_abi` | slot order is declaration order; see §3 item 6 |
| Protected types | `native_abi` | the consumer may construct one (it emits the allocation and mutex setup); entries are called by symbol |
| Async | `rt_abi` | an async function returns a `LyricTask*`; the coroutine frame stays private to the object that defines it |
| Panics | none | no unwinding (D-N-003); `lyric_guarded_call` recovery crosses library frames with `longjmp`. On Windows x64 this relies on unwind tables, which clang emits by default **(guess)** |
| Panic locations | none | the file field is the package name (`panicFile = ctx.mainPkg`), so no source paths are embedded |
| Contracts | behaviour | compiled into the library with its `contracts` setting; the native backend has no `__lyric_pre_<f>` entry points yet (docs/70 §10.2), so blame stays callee-side as it is today. Adding them is a `native_abi` bump |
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
| no directory for the consumer's triple | error naming the package and the published triples |
| settings differ (features, defines) | error naming the setting (Q-NP-005) |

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

**Recommendation: ship `Lyric.Stdlib` prebuilt per triple with the compiler,**
as `.NET` and JVM do (D1551, D1559), laid out as §2.

It is a requirement rather than an optimisation: a prebuilt library's references
into `Std.*` need one definition of each symbol and of each piece of module
state, and compiling the stdlib per program from source with reachability
pruning cannot supply the symbols a library references.

- It is built with every public and `internal` symbol exported, then stripped
  per program by section garbage collection.
- The native consumer reads `Std.*` through interfaces (docs/70 phase 5c). The
  D301 check cache then has nothing to cache and is deleted, as its own header
  anticipates.
- Build time: the stdlib's codegen and `clang` time disappears from every
  build. The size of the gain is not measured; D301's figures (2.2 to 2.7 s for
  small programs with a warm check cache) are totals. N-P2 records before and
  after.
- A build with sources reachable (the development tree) keeps compiling the
  stdlib from source, as dotnet and JVM do; a from-source stdlib and prebuilt
  third-party libraries cannot be mixed unless the drift check of §4.3 passes.

## 8. Distribution, restore and publish

**Recommendation: the same `.nupkg`, under a top-level `lyric-native/` folder.**
NuGet ignores unknown folders. `runtimes/<rid>/native/` is not used because
NuGet would copy those files into .NET application outputs. Maven is not
involved.

- **Publish.** For a package whose `targets` include `native` (D603),
  `lyric publish` builds each triple of `[native] publish_triples` (default:
  every supported triple) and adds the `lyric-native/` tree. A triple that fails
  to build fails the publish.
- **Registry limits.** One package holds all triples. Size is expected to be
  modest per triple **(guess, measured in N-P3)**; nuget.org's package limit is
  250 MB.
- **Restore.** `lyric restore` already downloads registry packages for native
  (`cli/cli_restore.l` `runRestoreFor`); the build reads `lyric-native/<triple>/`
  from the NuGet cache. The `[native.libs]` and `extra_libs` declarations of the
  package's embedded `lyric.toml` must be collected for registry dependencies,
  as `collectDepNativeLibs` does for local ones today, so that C libraries
  travel transitively.
- **Lock file.** `lyric.lock`'s SHA-512 of the `.nupkg` already covers every
  file in it; nothing new.
- **Triple selection.** `--triple`, then `[native].triple`, then the host, as
  the build does today.
- **Local dependencies** (path, workspace, git) keep compiling from source into
  the program.
- **Discovery.** `lyric search` keeps the `lyric-target-native` tag (D602); the
  published triples are listed in the package description **(proposal)**.

## 9. Requirements on the package interface

For the session that owns the format (nothing here is edited by this design):

1. Native layout of opaque types and whether each is a by-value record
   (D157). PR #10318 names "format 15" for the missing field layout.
2. Linkage table rows for target `native` (the format 13 fields are enough:
   empty owner, symbol, ABI tag) for functions, impl methods, protected-type
   members, hidden exports, module `val` accessors and the per-package
   initialiser. Impl methods and initialisers need keys.
3. Bodies of interface default methods must be carried, since a consumer's
   `impl` needs code to put in the slot and native has no runtime default
   dispatch **(to be checked against the current producer)**.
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
  Byte identity is only expected for the same clang version.

## 11. Open questions

| Id | Question | Options (recommendation first) |
|---|---|---|
| Q-NP-001 | What is the artifact? | (a) static archive of native objects per triple; (b) (a) plus optional bitcode for LTO from the start; (c) shared libraries |
| Q-NP-002 | How is it distributed? | (a) `lyric-native/<triple>/` inside the same `.nupkg`; (b) one satellite package per triple; (c) release assets with a pinned SHA-256, as D192 |
| Q-NP-003 | What must match between library and consumer compiler? | (a) `native_abi` and `rt_abi` integers, republish when they change; (b) the exact compiler build; (c) (a) plus Lyric sources in the package as a from-source fallback |
| Q-NP-004 | What happens when a dependency changed after a library was built? | (a) error when a referenced declaration differs; (b) error when the whole public surface differs; (c) warning only, as W0044 (unsafe on native) |
| Q-NP-005 | Features, defines, overflow and contract settings | (a) one published variant with default features and release settings, a consumer asking for other features gets an error; (b) the publisher declares extra variants; (c) source fallback |
| Q-NP-006 | Which prebuilt stdlib ships in a compiler release? | (a) every supported triple; (b) the host triple, others downloaded by `lyric restore`; (c) the host triple, other triples compile the stdlib from source (no registry libraries there) |
| Q-NP-007 | Interfaces with generic methods across a library boundary | (a) build error until needed; (b) design separate-compilation dispatch first |
| Q-NP-008 | Should local (path, workspace, git) dependencies also be built as archives and cached? | (a) no, source as today; (b) yes, for build time |
| Q-NP-009 | Which triples does `lyric publish` build by default? | (a) all supported, narrowed by `[native] publish_triples`; (b) only those listed; (c) the host only |

## 12. Phases

Each phase is one shippable slice. New diagnostic codes are allocated when
implemented.

- **N-P0: separate compilation.** §3, the runtime version of §6, and the native
  linkage table writer. An internal switch builds a path dependency to an
  archive and links the program against it (the consumer still reads the
  source). Test: `scripts/ci/native-prebuilt-link-e2e.sh` builds fixtures with
  generics, interfaces, protected types, async, module values and two libraries
  sharing a third, both ways, and compares output; one leg runs under
  AddressSanitizer with everything instrumented.
- **N-P1: consume from the interface.** The native checker and code generator
  read a dependency from `.lyri` plus archive, specialise carried bodies with
  `hiddenEmitted`, and enforce §4.2 and §4.3. Test: the same script with the
  library sources deleted; native legs of `private-helper-carry-e2e.sh` and
  `linkage-restored-e2e.sh`, including a negative case for each mismatch.
  Closes #10262.
- **N-P2: prebuilt stdlib** (with docs/70 phase 5c). Test: a release-layout
  native build with no stdlib source; build times recorded.
- **N-P3: registry.** Publish, restore, native-library propagation, for the
  host triple. Test: `scripts/ci/native-registry-e2e.sh` publishes to a local
  feed, restores and runs a consumer.
- **N-P4: every triple.** Cross-compiled publish; consumers on Linux, macOS,
  Windows and wasm32-wasi (module and component shapes).
- **Later:** bitcode and LTO, debug information (with docs/63 B4), caller-side
  contract entry points.

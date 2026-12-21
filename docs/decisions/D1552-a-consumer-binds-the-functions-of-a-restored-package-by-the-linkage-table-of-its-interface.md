# D1552: a consumer binds the functions of a restored package by the linkage table of its interface (docs/70 phase 5b, §9.5)

**Status:** accepted; implemented for functions on MSIL and the JVM. Follows D1544 (format 13), D1208 and D1222 (hidden exports). Owner ruling of 2026-12-21: the table is built now; the owner schedules the release and the republish.

## Decision

1. **Writers.** After a package is emitted, each backend records the names it gave the package's functions in the interface it embeds, for every exported non-generic function and every hidden export (`IfDecl` of kind function with one path segment):
   - `Msil.Linkage.withDotnetFunctionLinkage` (`lyric-compiler/msil/linkage.l`): owner `<Pkg>.Program`, the emitted method's name, shape `(<param keys>)<ret key>` from `msilTypeKey`. The bridge embeds each package's interface after its items exist (a project build moved the call after the code-generation loop; a single-file build already ran there).
   - `Jvm.Linkage.withJvmFunctionLinkage` (`lyric-compiler/jvm/linkage.l`): owner the package's internal class name, the name and descriptor read from the emitted class file (`Jvm.ClassReader.parseClassWith`, which also lists the `ACC_SYNTHETIC` methods that hidden exports are, D1222). `recordJvmLinkage` completes each `META-INF/lyric/<Pkg>.lyri` entry before the jar is written.
   Each package's default thunks (`__lyric_default__...`, D482), which the contract metadata names and the interface does not declare, get an entry too (key `Pkg::<thunk>()`). Entries carry `ifLinkHidden` for a hidden export. A function the interface declares that has no emitted method of its name and arity gets no entry.
2. **Keys and lookup.** An entry's key is the declaration's DefPath key (`Pkg::name(P1,P2)`). A consumer holds the declaration as the interface or the contract metadata rebuilt it, whose type spelling can differ from the producer's, so it finds the entry by package, name and arity (`Lyric.Iface.lookupFuncLinks`, `funcKeyArity`). Overloads of one arity share owner and member name, so the first entry serves.
3. **Consumers.**
   - MSIL: `registerRestoredFunc` takes the host class (TypeRef) and member name from the entry (`CodegenCtx.restoredLinks`, filled per restored package from its interface in the project bridge) instead of `<package>.Program` and `fn.name`. This also serves a hidden export a carried body reaches (D1208).
   - JVM: `hiddenExportCallee` takes the owner and member name from the entry (`Jvm.Linkage.restoredJvmLinksOfPackage`, set once per build from the restored interfaces). The parameter and result types still come from the checker's signature. Exported functions of a restored package are bound through the signature registries built from the synthesised source (D1304), whose class owner is the package's class; moving them onto the table needs the TIR callee path and is tracked as a follow-up.
4. **Strict.** One name is exempt: the copies of private helpers that `generic_carry.l` writes into the contract metadata (`__priv_<Pkg>_<name>`) are emitted in the consumer and never bound through the declaring package's host class, so the interface has no entry for them; the exemption is one named function (`isGenericCarryCopyMsil`, matching `__priv_<Pkg>_` for the package itself, never a bare prefix) and disappears when #10263 deletes `generic_carry.l` (D1543). A restored package whose interface records a table for the target and has no entry for a function the consumer needs is a diagnostic, `I0009`, naming the package, the function and the arity; the build does not reconstruct the name. An interface with no table for the target (a package built before its producer wrote one, or formats 8 to 12) is read as before, until the republish.

## Verification

`scripts/ci/linkage-restored-e2e.sh` (both targets): a library with a function with no parameters, plain functions, a collection parameter, and a generic whose carried body calls a private helper is built; `lyric interface dump` shows an entry per exported and hidden function, the helper marked hidden; an application builds against it and prints the specified output. The restored fixtures `msil-via-tir-restored*`, `private-helper-carry-e2e.sh`, `hoisted-callee-cross-package-e2e.sh` and `interface-embed-e2e.sh` pass unchanged.

## Release notes

An interface written by this compiler is read by older compilers only up to format 12 (D1544). A consumer built by this compiler reconstructs the names for restored packages built before it, so an unpublished library keeps working until the ecosystem is republished.

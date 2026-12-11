# D1347: the JVM TIR lowering knows the generic interfaces and the opaque types of other packages (docs/70 phase 5b part 4)

**Status:** accepted; implemented. Closes #9933 and #9934. Extends D993 (the interface classes the lowering is told of) and D1308 (the strict-tolerated set).

## Problem

Two families stayed on the AST path in strict mode because the TIR lowering could not tell that a symbol of another package was something the declaring package emits:

1. A parameter, argument or local of a generic interface of another package (`Holder[Int]`, `a parameter of type HLib::Holder[Int]`), and a call through such an interface (`h.twice(5)` where `twice` is a default method, `a call through an interface the code generator does not emit`). The class of an interface comes from `ifaceClassOf`, which asks the code generator whether `<package>/<Name>` is an interface it emits. That registry is seeded with the interfaces of every package of the bundle under the key `~ifaceK~<package>.<Name>`, but the seed was written only for a non-generic interface (a generic one was seeded under `~iface~` for `impl Holder[Int] for X` alone), so the answer for `HLib/Holder` was no.
2. A field read of an opaque type of another package at a value argument (`a field read of VgLib::Win[2]`): the consumer's instance of a generic member of the opaque type (`Win.sum[N]`, specialised in the consumer, D1210) reads `self.cells`. `opaqueOf` refused any opaque type outside the unit's own package, on the ground that its constructor is package-private. The constructor, the `$name()` accessors and the `$name(v)` mutators are `ACC_PUBLIC` (`lowerOpaqueCtor`, `lowerOpaqueAcc`, `lowerOpaqueSet`), the AST lowering reads and writes them from another package when it specialises a generic of the declaring package (D173), and the checker has already decided who may name the fields.

## Decision

- `collectFileDeclaredTypeFqns` seeds `~ifaceK~<package>.<Name>` for every interface, generic or not. The bare-name seed stays non-generic only (a bare reference to a generic interface erases to `Object` in a signature), and `~iface~` stays as it was. A generic interface then has a class for the lowering (`jvmTyOf` gives `Object` at an applied use, the class at an unapplied one, a call through it is `invokeinterface` of the declaring package's method, with the receiver checkcast as D1023 has it), and its default methods are the declaring package's (`<class>#<method>` is the registry's key, `isInterface` is its `sig.isIface`).
- `opaqueOf` takes an opaque type of any package of the bundle, so a construction, field read, field write and `out`/`inout` field place of an opaque type lower from TIR wherever an instance of the declaring package's generic is lowered.
- `strictTolerated` drops the five prefixes (#9933: `a parameter of type `, `an argument of type `, `a local of type `, `a field read of `; #9934: `a call through an interface the code generator does not emit`). A function that stays on the AST path for such a reason is `J0010` again; none is on the census of the corpus.

The interface is not read back from a restored package's `.lyri` here. On the JVM a restored package is a synthesised source in the same registries as a package of the build (`Lyric.RestoredPackages`), so the registries already hold what the interface carries, and a restored generic interface and a restored opaque type take the same path as one of a sibling package. Building the registries from the interface's declarations instead is D1304 stage 3.

## Verification

`scripts/ci/jvm-via-tir/restoredgeneric/` (two packages: a generic interface with a default method, a function over `Holder[Int]`, and a value-generic opaque type with a generic member; the consumer implements the interface for a record and a generic record, calls the default method through the interface and on the implementors, and reads the opaque type's fields through the member): every function is lowered from TIR, the output equals the AST build's and the specified output (`jvm-via-tir-e2e.sh`). The repros of the issues (the generic-interface restored-package and default-method cross-package self-tests, `value-generic-record-e2e.sh`) report no fallback on the JVM.

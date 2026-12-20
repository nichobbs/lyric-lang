# D1350: the MSIL TIR lowering types a generic interface of another package of the build (docs/70 phase 5b part 4)

**Status:** accepted; implemented. Extends D1348 (restored generic interfaces) to the packages of the same build.

## Problem

A parameter, argument or local of a generic interface that another package of the same build declares (`bump(h: in Holder[Int])` with `Holder` in a sibling package) stayed on the AST path on dotnet (`a parameter of type HLib::Holder[Int]`, `an argument of type ...`), and so did a call through it: the unit's own generic interfaces are in `TirLowerEnv.genericIfaces`, and D1348 added the restored ones to `externOf`, but a sibling package's were in neither.

## Decision

`CodegenCtx.genericIfaceArity` (D1348's `restoredGenericIfaces`, renamed) holds every generic interface by FQN and arity: `preRegisterPackageTypeNames` registers those of the build's packages before any package is tokenised, `registerRestoredInterface` those of restored ones. `externOf` answers `ExGenericIface` for a name in it and `externMethodMsil` takes the owner's arity from it as well as from `genericTypeArity`, so a closed use of the interface is the CLR interface instantiated by name and a call through it is a `callvirt` on the closed instantiation, as for a unit's own. The table is read by the TIR lowering only; the AST lowering still takes a generic interface's types from `genericTypeArity` and its own registrations.

## Verification

`scripts/ci/msil-via-tir-bundle-generics/` (a two-package project: `Holder[T]` with a default method in one package, an `impl Holder[Int]`, a function over `Holder[Int]` and calls through and on it in the other), run by `msil-via-tir-restored-e2e.sh`: every function of the application is lowered from TIR, the output equals the AST lowering's and the specified one.

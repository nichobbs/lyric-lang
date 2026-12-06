# D1170: the package interface carries each callable's `requires:` and `ensures:` clauses as typed TIR (interface format 9; docs/70 phase 5b, slice 1)

**Status:** accepted; implemented. Extends D321, D324 and D460; the contract half of docs/70 §9.2 and §10.1.

## Context

A package interface recorded signatures and parameter defaults but no contracts (D321: "bodies, contracts, the linkage table and hidden exports are not in the model yet"). Everything phase 5b and 6 builds on contracts of an imported callable needs them as data: the cross-file and cross-package half of #9737 (an `impl` of another file's or package's interface inherits its clauses), the verifier's call rule over imported contracts (6b), and the caller-side checks of 6a. Each had only the source text of the dependency, re-parsed, to read them from.

## Decision

1. `IfDFunc` gains `contracts: IfContracts` (`iface_model.l`): `carried`, the callable's parameters as locals (`params: List[LocalDecl]`, the ids the clauses name, the receiver first when the declaration leaves it implicit), the `requires:` clauses (`pre`) and `ensures:` clauses (`post`) as typed `TExpr`s with their source texts (`preTexts`, `postTexts`, what a violation message prints) and the declarations they name (`entries`, as for defaults, D482). `noContracts()` is the value for a callable with no clause.
2. The expression codec records the kinds a clause is made of beyond the default subset: `XLocal`, `XResult`, `XOld`, `XField`, `XShort` (`and`, `or`, `implies`, `??`), `XIf`, `XIndex` (every `IndexKind`) and `XForall`/`XExists` with their binders (tags 7 to 15). `contractCarriable` is the predicate; defaults keep `defaultCarriable`, and the writer refuses a default outside it as before (`putDefault`).
3. A clause the producer cannot build or the codec cannot record makes the callable's `contracts.carried` false (and its lists empty), and the dump prints `contracts: <not carried>`: a consumer must not read an empty list as "no contract" when `carried` is false.
4. Producer: `buildPackageContracts` (`tir/build/build_pkg.l`) builds every function, member (record, protected, `impl`: an `impl` member's list starts with the clauses it inherits, D1032) and interface method that declares a clause, through the same signature-only builders defaults use (`buildFnDefaultsDecl`, `buildMemberDefaults`; `interfaceSigSites` now also selects interface methods with clauses), keyed by DefPath like defaults.
5. Consumer API, the one for "the contracts of an imported function": `contractsOf(iface, key)` over a decoded interface and `readCarriedContracts(dep, cache, key, interner)` over the build's registered interfaces (`build_carry.l`), numbered in the reader's `DefPathInterner`.
6. The format version is 9. The reader rejects any other version with the version in the message, so a seed-built (format 8) artifact is told apart from a current one; the stage-2 rebuild builds the stdlib and compiler packages before consuming them, so no old-format reader is needed (docs/70 §12.3).

## Verification

`iface_self_test.l` (round trip of every carried clause kind and of the not-carried marker, the golden dump at format 9) and `iface_build_self_test.l` (a function's, an interface method's and a record method's clauses are recorded with their texts and parameter locals and read back from the bytes through `contractsOf`).

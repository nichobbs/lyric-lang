# D1614: an imported alias's target is read in the scope of the package that declares it (docs/70 §4.4, #8894)

**Status:** accepted; implemented. Follows D344.

## Context

`import P.{Apply}` brings the alias `Apply` but not the names its target uses, and a target may name a type of a package the importer does not import at all. Both failed with T0010 on every backend: the checker expanded the target in the importing package's scope, and the JVM and native bridges substituted the target text into the importing file before the check.

## Decision

- The checker resolves an alias declared by another package in that package's scope (`resolveAliasDecl`, `enterDeclaringScopeIfForeign`).
- The JVM and native bridges substitute only the package's own aliases before the check. Their code generators read the types the declarations spell, so imported aliases are spelled after the check: in the middle end's output, and on the JVM also in the copy the signature registries are built from.
- `Lyric.Resolve.aliasTargetsFor` spells each type of an imported alias's target so that the importing file reads the same declaration: qualified with its package when the bare name would not.

## Verification

`emitter_project_self_test.l` builds and runs a selective import of an alias over the declaring package's type and over a type of a third package, on MSIL and JVM; `llvm_project_self_test.l` covers the third-package case on native.

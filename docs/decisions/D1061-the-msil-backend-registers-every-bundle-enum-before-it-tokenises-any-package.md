# D1061 - The MSIL backend registers every enum of a bundle before it tokenises any package

**Status:** shipped (#9069 item 1)

## Decision

An enum is an `I4` ordinal in an MSIL signature (the #3196 model, `registerEnumDeclMsil`), but only once the code generator's `enumTypeNames` knows the type. A project build registered an in-bundle enum while tokenising its own package (`addPackageTokens`), so a package listed in `[project.packages]` before the package declaring an enum it names saw an unknown type, encoded it as a class reference and then misread it: `InvalidProgramException` reading a sibling record's field of the enum type, `TypeLoadException ... value type mismatch` on `match`. The JVM backend was unaffected, and restored artifacts already had a second registration pass for the same reason.

`preRegisterPackageTypeNames`, which `Msil.Bridge` runs for every package of the bundle before any package is tokenised, now registers each package's enums too (`IEnum` arm, `registerEnumDeclMsil`, idempotent with the later registration). The representation of an enum no longer depends on package order.

## Consequences

`scripts/ci/enum-package-order-e2e.sh` builds a three-package fixture (the package declaring the enum, a package whose record holds it, the entry package that reads the field and matches on it) with the declaring package listed first and last, on dotnet and the JVM, and checks the output. The TIR path of the MSIL port (docs/70) has the same obligation: an enum's kind is a property of its declaration, never of the order packages are emitted in.

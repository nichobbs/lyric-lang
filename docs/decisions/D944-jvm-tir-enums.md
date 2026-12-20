# D944: enums are lowered from TIR on the JVM (docs/70 phase 4b, slice 12)

Status: accepted; shipped. Slice 12 of the plan of D930.

## Decision

An enum of the unit is the class `Pkg/Name` the code generator emits (`LEnumType`: a Java enum with one `public static final` field per case). The code generator tells the lowering which classes are enums (`TirLookups.isEnum`, from the file's `IEnum` items), the value of a case is `getstatic <class>.<Case>`, `==` and `!=` on two enum values compare the references (each case is a single instance), and a case pattern is a reference comparison against the case's static field. Orderings, `toString` and enums of other packages stay on the AST path.

## Verification

`scripts/ci/jvm-via-tir/enums.l` (cases as values, a `match` over all cases, `==` and `!=`) is built both ways by `jvm-via-tir-e2e.sh`.

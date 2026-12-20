# D1210: a JVM TIR call of another package's generic function links the specialisation the AST lowering emitted in the calling package (docs/70 phase 3c part 11)

**Status:** accepted; implemented. Extends D1001 (instances placed in the package that declares the generic) and D1153.

## Context

`Tir.Mono` under the JVM policy names an instance by its generic's DefPath (`Ui.Core::stay[Customers.List.Logic::Model,Customers.List.Logic::Effect]`) and `instancesByPackage` places it in the package that declares the generic (D1001). The AST lowering, which still drives the code generator, emits the specialisation of another package's generic in the package of the call (`stay__Model__Effect` in `Customers.List.Logic`). A TIR call of the instance looked it up in the declaring package, found nothing, and counted `a call of a function the code generator does not know` (168 JVM functions in the 2026-12-07 corpus census).

## Decision

`Jvm.TirLower.calleeFor` looks an instance of another package's generic up in the package being lowered first, under the AST lowering's name, and only then in the declaring package. The instance in the declaring package stays the one the strict mode (D1124) links, when no AST specialisation exists.

## Verification

`jvm-via-tir-project-e2e.sh` requires no `does not know` fallback in the two-package project; `examples/ui-customers` lowers 13 of 19 functions of `Customers.List.Logic` (was 12), 8 of 11 of `Customers.Edit.Logic` (was 5) and 17 of 26 of `Customers.Edit.View` (was 6).

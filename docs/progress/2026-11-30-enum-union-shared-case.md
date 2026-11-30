# A case name an enum and a union share is typed from the expected type (docs/70 phase 3c, D919)

## What shipped

- A payload-less union case and an enum case of one package with the same name are typed from the expected type, as two enums' shared case is (#9544): `var s: Status = Ready` with `enum Status { case Ready }` and `union Wrapper { case Ready }` is `Status`'s case, not T0061.
- The checker records the type each such read settled on and the pipeline writes it `Type.Case` before the backends, which resolved a bare shared name by their own lookup (the JVM to the union, MSIL to the enum): every target builds the case of the expected type.
- `typechecker_self_test.l` pins the enum and union readings and the rejection against another type.
- `enum_union_case_self_test.l` runs the enum and union readings (binding and argument) on dotnet and the JVM.

# A case name an enum and a union share is typed from the expected type (docs/70 phase 3c, D919)

## What shipped

- A payload-less union case and an enum case of one package with the same name are typed from the expected type, as two enums' shared case is (#9544): `var s: Status = Ready` with `enum Status { case Ready }` and `union Wrapper { case Ready }` is `Status`'s case, not T0061.
- `typechecker_self_test.l` pins the enum and union readings and the rejection against another type.

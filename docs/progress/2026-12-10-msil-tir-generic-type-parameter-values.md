# MSIL on TIR: `==` and `toString` on the type parameter of a generic type's members (docs/70 phase 4c part 17, D1318)

`==`, `!=` and `toString` on values of the owner's type parameter lower from TIR (box through the VAR TypeSpec, `Object.Equals`, null-safe `Object.ToString`). Pinned by `generic_members.l` (14 of 15 functions from TIR).

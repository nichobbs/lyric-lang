# 2026-12-07: the interface carries the bodies of generic type members (D1226)

docs/70 phase 5b, part 3, slice 2.

- `buildMemberBodies` records the bodies of members of generic types and generic members, keyed by the method's DefPath.
- `readCarriedBody` rebuilds the implicit receiver, the owner's type parameters first and `ownerParamCount`, renumbering the signature's parameters to the body's convention.
- A self-test reads the methods of a generic record and a generic protected type back; the census stays at 115 of 115. Members of generic `impl`s are the next slice.

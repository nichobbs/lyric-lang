# 2026-12-07: members of generic impls are carried in the interface (D1227)

docs/70 phase 5b, part 3, slice 3.

- A generic `impl` of a `pub` type declares a method per member with a body, nested under the impl; `buildMemberBodies` builds them.
- `readCarriedBody` takes the owner's parameters from the impl and the implicit receiver from its target type.
- Self-tests: `iface_build_self_test.l` reads an impl member back with its receiver and `ownerParamCount`; `iface_items_self_test.l` proves a reader without bodies ignores the new declarations. Census 115 of 115.

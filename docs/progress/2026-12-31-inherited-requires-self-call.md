# An inherited interface clause may call a method through `self` (#10566)

An interface method's `requires:`/`ensures:` is now checked with `self` as the
interface, and an implementation upcasts its receiver to it, so
`requires: level >= self.floor()` builds on every target instead of failing
with T0245 or I0002.  Covered in `method_contracts_self_test.l`.

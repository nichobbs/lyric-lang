# An unreadable host hierarchy warns T0271 (#8787, D1671)

An assignment from an extern type whose supertypes the bridge cannot read is
still accepted, and now reports T0271 once per host type instead of passing
silently.  Covered in `typechecker_self_test.l`.

# The interface producer records each type's invariants (D1250)

docs/70 phase 6b, part 2, slice 2. `Lyric.Tir.Build.buildPackageInvariants` builds the `invariant:` clauses of every record, exposed record, opaque and protected type as typed expressions over the `self` local, and the package interface records them in `IfDecl.invariants` (format 11, D1217): `complete = false` when a clause cannot be recorded or the type is generic, so a consumer keeps the AST path for it. 3c part 12 reads them to synthesise `__lyric_checked_T` for a carried generic (D1238). Tested in `iface_build_self_test.l`.

D1251: a generic record's, exposed record's and opaque type's clauses are recorded too, over the type's own parameters (`TParam(type, i)`), so 3c part 12 can substitute an instance's arguments.

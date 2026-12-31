# Type-parameter substitution is by binder only (#8780, D1670)

The type checker's name-only `substituteTyParams` is gone; every caller passes
the binder of each generic name (`substituteTyParamsOwned`).  A method that
binds its own parameter under its owner's name (`Box[T].pass[T]`) is no longer
rewritten by the receiver's type argument.  Covered in `typechecker_self_test.l`.

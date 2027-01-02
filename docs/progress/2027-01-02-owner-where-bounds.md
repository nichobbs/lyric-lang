# `where` bounds on a type or `impl` apply (#10698)

A method can now call what the bounds of its record, protected type or `impl` promise, a record or union construction
checks them, and a bounded `impl` applies only to type arguments that meet them (D1706).

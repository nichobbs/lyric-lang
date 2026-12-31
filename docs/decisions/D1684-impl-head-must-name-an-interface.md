# D1684 - The head of an `impl` must name an interface, and the backends take it from the typed IR (#9161)

**Status:** shipped.

## Context

The MSIL backend resolved `impl I for T`'s interface name from the AST with its
own scope tiers, one of the copies of the name-scope rule that #9161 removes.
The checker resolved the same head into a discarded diagnostic list and skipped a
name it could not find, so `impl Nope for R` ended in an internal compiler error
on `--target dotnet` and in a misattributed T0211 on `--target jvm`.

## Decision

The checker reports an unknown interface head (T0010, T0014 when qualified) and a
head that names a type that is not an interface (**T0273**).  The MSIL backend
reads the interface from the typed IR's `TImplDecl.iface` symbol and does no name
lookup for it; an external interface is the symbol whose DefPath is in the
`extern` package.

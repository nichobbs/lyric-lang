# Contract clauses of generic interfaces reach their implementations (#10602)

An `impl` of a generic interface whose method had a `requires:` or `ensures:` failed with I0002, and so did an `impl`
that gave the interface's parameter names to different parameters. The typed-IR builder now binds the interface's type
parameters to the `impl`'s arguments while it builds the inherited clauses, and binds the interface's parameter names
by position for those clauses only, so an implementation may swap them (language reference §6.1.1).

`lyric fmt` also printed a `where` clause after the opening brace of a record, union, opaque or protected type,
interface or `impl`, so it refused every such file; the clause now stays before the brace.

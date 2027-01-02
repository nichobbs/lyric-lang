# D1730: the checker's method-arity table is deleted (#8613)

**Status:** accepted; implemented.

## Context

`SymbolTable.methodCallArities` told backends which overload a method call bound to (#7828, #8098). Every backend now takes the callee from the typed IR, and every bridge passed an empty map for the table's output. The MSIL bridge also copied `calleeSites` into a map that its code generator never read.

## Decision

The table, its pipeline output, the decoding helpers in `Lyric.Parser` and the MSIL `calleeSites` plumbing are deleted. The tests of which overload a call binds read the callee the checker recorded for the typed IR (`calleeByNode`).

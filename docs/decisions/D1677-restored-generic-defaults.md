# D1677: restored defaults cover generic functions and generic `impl` methods (#8076)

**Status:** accepted; implemented. Supersedes D168 item 4's exclusion of generic `impl` methods.

## Context

A generic function's default that named its type parameter (`b: in Option[T] = None`) failed to compile even within one package: the checker typed the default `Option[<error>]`. Across a package boundary, the interface reader also dropped every method of a generic `impl`, so a call that left the argument out silently took the interface member's default instead of the `impl`'s.

## Decision

1. A declared initialiser whose type is closed over the declaration's own type parameters takes that type where the checker left a hole.
2. A package interface's generic `impl` carries its defaulted method heads to a consumer, as a non-generic one does.

## Not covered

A default whose type names `Self` (`o: in Option[Self] = None`), and a list literal default over a type parameter (`b: in List[T] = []`), still do not compile. #8076 stays open for them.

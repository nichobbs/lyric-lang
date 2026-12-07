# D1174: extern aliases of one host type are one type in the census; an extern item takes its declared name (docs/70 phase 5b)

**Status:** accepted; implemented. Follows D1171 and the coordinator's ruling on the `Std.Time` difference. No format change (the declared name is already `IfAttrs.declName`).

## Context

One host type can be declared under several names, in one package or across the standard library (`extern type Instant = "System.DateTime"` in `Std.TimeHost`, `FileTime` for the same host elsewhere). A `Ty` names it by host (`TExtern`), so a signature rebuilt from the interface says one of the names and the written one is not recoverable. The census reported `Std.Time` as 0 of 30 although every alias denotes the same type and resolves in the package's scope.

## Decision

1. An extern type item built from the interface takes the declared name of its own declaration (`IfAttrs.declName`), so a package that declares two aliases of one host gets both items.
2. The census renames every alias of a host to the smallest alias on both sides before comparing, using the extern declarations of every interface it loaded (`--with` libraries included), so a signature that names an alias another package declared compares equal.
3. `@io`, like `@pure`, is not compared: the contract metadata of a function that carries `@stable` before `@io` lost it, and the interface, built from the source, has it.

No interface needs the aliases of a host to be one declaration; keying extern declarations by alias name (the first plan) was not needed.

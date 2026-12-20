# D1106: Interfaces whose methods leave the receiver implicit are registered with the TIR lowering on dotnet (docs/70 phase 4c, part 6, slice 3)

**Status:** accepted; implemented. Extends D970.

## Context

D970 lowers calls through an interface and makes the interface a parameter, result and local type, but the linkage table registered an interface only when the DefPath key of one of its methods, less one, gave the number of parameters the AST lowering registered the method with. That holds when the declaration writes the receiver (`func area(self: in Shape): Int`), where the key lists `self`. A method that leaves the receiver implicit (`func handle(req: in Request): Response`, the form `lyric-web`, `lyric-ws`, `lyric-mq` and the other ecosystem interfaces use) has a key without it, so the arity was off by one, the AST registry lookup missed, the interface was not registered, and every function with such an interface as a parameter, result or local type (`Handler`, `Middleware`, `MessageQueue`, ...) stayed on the AST path: the largest group of the ecosystem census ("a parameter of type #N").

## Decision

The number of parameters of an interface method counting the receiver is the length of the TIR signature (`TSig.params`, which has the receiver first whether it is written or not), not the key's arity. The registration, the registry key and the parameter loop use it.

## Verification

`scripts/ci/msil-via-tir/ifaces_implicit.l` (two interfaces with implicit-receiver methods, implementations, a function that returns an interface, one that takes a middleware and a handler) is lowered completely and prints what the AST path's build prints. The `lyric-web`, `lyric-mq` and `lyric-cache` censuses no longer report their interface parameters.

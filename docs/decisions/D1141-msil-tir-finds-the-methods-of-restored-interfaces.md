# D1141: The methods of interfaces of restored packages are known to the TIR lowering (docs/70 phase 4c, part 8, slice 1)

**Status:** accepted; implemented. Extends D1119.

## Context

The AST lowering registers a restored interface's methods (`registerRestoredIfaceMethod`) under `<package>.<Interface>/<method>` with no parameter count, because an interface method cannot be overloaded, and its parameters under `<key>#<i>`. The TIR lowering looked up a method of another package (`externMethodMsil`, D1119) only under `<package>.<Owner>/<method>/<count>`, the key of record and in-bundle interface methods, so every call through `CacheStore`, `SessionStore`, `DbConnection`, `StorageBucket`, `MessageQueue`, `JobScheduler`, `TranslationStore` and `FlagStore` of a restored package was a fallback ("a call of an interface method the code generator does not know"; about 50 calls in the ecosystem census).

## Decision

When no counted key exists, `externMethodMsil` falls back to the uncounted key and counts the `#<i>` parameters. It accepts the method when the count is the call's arity (the declaration omits `self`) or one less (it writes `self`), the rule the counted keys already follow.

## Verification

The ecosystem census (`scripts/ci/msil-via-tir-census.sh`) no longer reports the interface methods of `lyric-conformance`, `lyric-testing` and the other libraries that restore interface packages.

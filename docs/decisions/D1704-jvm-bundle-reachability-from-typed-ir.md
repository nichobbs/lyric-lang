# D1704: The JVM judges which bundled packages a program calls from the typed IR (#9161)

**Status:** accepted; implemented.

## Context

A codegen panic in a bundled package fails a `--target jvm` build when the program calls that package (J002) and is noted and skipped otherwise (J003). The bridge decided which was which with its own walk of the AST: a registry of placeholder signatures built before the middle end, an import-aware view of it per file (`importAwareRegistry`, a copy of the checker's name-scope rule, #9161), and a hand-written visit of every expression form to collect call names. It saw only top-level functions, so a call made through a method, an interface or a module value was not followed.

## Decision

- The packages a program calls are computed from the typed IR, after every middle end has run: the symbols named by calls and global reads, starting from every function, value and wire of the user's package and the project's packages. An interface call reaches every `impl` member of that interface, and a wire call reaches the wire's members.
- A middle-end panic in a package the program does not own is recorded and judged after the loop.
- The placeholder registry, `importAwareRegistry`, the AST call walk and the registry's package-private markers are deleted.

The woven `call.elapsed` instrumentation needs no special root: the call to `Std.Time.monotonicNanos` is in the typed IR.

## Consequences

The JVM backend no longer has a name-scope rule of its own, which completes the JVM part of #9161. Calls made from `impl` methods and interface dispatch now count, so a codegen failure behind one is J002 where it was J003.

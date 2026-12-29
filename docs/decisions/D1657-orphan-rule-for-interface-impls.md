# D1657: `impl I for T` follows an orphan rule; a foreign target is wrapped on the managed targets (#10456)

**Status:** accepted (owner decision, 2026-12-29). The orphan rule is shipped; the dotnet and JVM adapter lowering is tracked in #10456.

## Context

An `impl` of an interface for a record declared in another package type-checked
and built on `--target native`, but failed code generation on `--target dotnet`
(I0004) and `--target jvm` (J0010): neither platform can add an interface to a
class that another compilation unit already defines.  The language reference did
not say whether such an `impl` was allowed.

## Decision

1. `impl I for T` is allowed for a `T` declared in another package.
2. **Orphan rule.**  The `impl` must be declared in the package that declares
   `I` or in the package that declares `T` (for a generic target, its head
   type).  Any other `impl` is **T0266** on every target.  A target with no
   declaring package (a primitive, a slice, a tuple) leaves only `I`'s package.
3. An interface or a target type from `extern type` / `import extern` keeps its
   previous rules (docs/51): the checker applies no placement rule to it.  A
   protected type keeps its stricter rule (T0136).
4. **Managed lowering.**  On `--target dotnet` and `--target jvm`, an impl of a
   local interface for a foreign type is lowered to a synthesized adapter class
   in the impl's package that implements the interface and holds the target
   value.  Converting a `T` value to `I` wraps it; a direct call on a `T` value
   calls the impl method statically without allocating; calls through `I`
   dispatch through the adapter; matching an `I` value back to `T` unwraps it;
   `==` on interface values delegates to the wrapped value's own equality
   (D1647).  `--target native` keeps its fat-pointer lowering.

## Alternatives rejected

- Rejecting every foreign `impl` with a diagnostic: it would remove the ability
  to give a local interface to a library type.
- Allowing any package to declare any `impl`: two packages could give the same
  interface to the same type, with no rule to choose between them.

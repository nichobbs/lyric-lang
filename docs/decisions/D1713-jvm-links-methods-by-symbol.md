# D1713 - The JVM backend links methods by symbol; a `Self` method has the concrete descriptor (#8894)

**Status:** shipped.

## Context

Free functions were already linked by `SymbolId` (#10676). Methods were still looked up in a registry keyed
`<class>#<method>` that `collectFileSigs` and `registerHeadOnlyImplsJvm` built from the AST. One entry per name and
parameter count meant the lowering had to detect shared names and give up on a call of one.

## Decision

- A method call is linked by the called symbol: the `TFnDecl` or `TTypeDecl` member that declares it, with the class
  taken from the call. A call that names no declaration of the build (an `impl` member of a restored package, a member
  of a per-value protected class) is found by class, name and parameter count in the typed declarations and `impl`
  rows. The AST registry is deleted.
- A `Self` parameter or result of a method with a body is declared with the implementing class, not erased to
  `java/lang/Object`. The synthetic bridge that already covers an `impl` spelling its target type supplies the
  interface's erased descriptor.
- A protected type's `impl` methods are the exception: they are emitted as entries with the interface's own
  descriptor (no bridge is emitted for a protected class), and calls take the same descriptor.

The MSIL backend is to use the same keying (member `SymbolId`, then owner, name and parameter count).

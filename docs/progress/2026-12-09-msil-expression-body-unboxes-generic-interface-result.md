# `--target dotnet`: an expression-bodied function unboxes a generic interface method's result (D950, #9533)

## What shipped

- `lowerFuncMsil` and `lowerMethodBodyTailMsil` coerce an expression body's tail value to the declared return through `coerceTrailingToRetMsil`, as the block-body arms already did. `func run(m: in Mapper): Int = m.map(5)` returned the boxed reference of the erased `U` as the `Int` (a different garbage value per run); it now returns `5`, and likewise for `Long`, `Double`, `Bool` and a by-value record.
- `interface_method_generic_self_test.l` covers value-type instantiations (`Int`, `Long`, `Double`, `Bool`, a by-value record), `Option[U]` and `List[U]` results, a default interface method with its own type parameter, a generic interface's generic method, impl and record method bodies, and explicit type arguments, on dotnet and the JVM.

## Notes

The JVM and native lowerings were correct; the fault was one missing coercion in the MSIL expression-body arm (D950).

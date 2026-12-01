# D950 - an expression-bodied function coerces its tail value to the declared return on `--target dotnet`

**Status:** accepted, implemented in `Msil.Codegen` (`lowerFuncMsil`, `lowerMethodBodyTailMsil`; #9533, found by docs/70 phase 4a part 14)

## Decision

1. **The cause.** A call through an interface to a method with type parameters of its own (`func map[U](self: in Self, d: in U): U`) is emitted against the interface slot's erased signature, where `U` is `object`; the call site tracks the result as `MObject` and relies on the sink to convert it. Every sink did, except the tail of an expression body (`func run(m: in Mapper): Int = m.map(5)`): the `FBExpr` arm of `lowerFuncMsil` and of `lowerMethodBodyTailMsil` (impl and record method bodies) only handled a `Never` tail (`MVoid`), so the boxed reference was returned as the `Int`, `Long` or `Double`. The result was a different garbage number on each run, with no verifier error (the reference and the value share the stack slot). A block body (`{ m.map(5) }`), `return m.map(5)`, a `val` binding and an operand of `+` already unboxed, so the existing self-test, which passes the result as an argument, never saw it.
2. **The fix.** The `FBExpr` arms call `coerceTrailingToRetMsil`, the helper the `FBBlock` arms already use, so `f(): T = e` and `f(): T { e }` lower the same tail: an `object` result is unboxed or cast to the declared return, a `Never` tail pushes the return's default, and a `Unit` body pops. A reference-typed return (`String`, `Option[Int]`, `List[Int]`) needed no change and still needs none; a by-value record is unboxed with `unbox.any`.
3. **Unchanged.** The interface slot, the impl method and the MemberRef signature were already consistent; the JVM and native lowerings were already correct.
4. **Out of scope, filed:** a generic method whose result is a container of its own type parameter (`Option[U]`, `List[U]`) fails on dotnet at any instantiation: the impl builds `Option<object>`/`List<object>` and the caller binds `Option<int>`/`List<int>`. The call site has no instantiated `U`, so converting it is a separate design; tracked as #9555.

## Tests

`interface_method_generic_self_test.l` (dotnet and the JVM): expression-bodied returns of `Int`, `Long`, `Double`, `Bool`, a by-value record and `String`; a default interface method with its own type parameter; a generic interface's generic method; an impl method and a record method with an expression body; explicit type arguments.

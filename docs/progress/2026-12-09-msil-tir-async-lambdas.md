# Lambdas in `async` functions lower from the typed IR on dotnet (docs/70 phase 4c part 16, D1298)

The typed-IR lowering of an `async` function (and async generator) now lowers the lambdas written in it: the state machine gets the captured-`var` cells and commits its closure classes like a plain function, and the AST lowering's lifted `__lambda_N` bodies of a function the typed IR took are stubs. `scripts/ci/msil-via-tir/async_lambdas.l` pins it in `msil-via-tir-e2e.sh`.

Census on main before this slice (libraries lower fully but for `no TIR body` and extern stubs): the compiler and standard library closure still reports, besides the AST monomorphiser's copies, host calls the code generator does not resolve (`Char.ToUpperInvariant`, `Convert.ToChar`, `BitConverter.SingleToInt32Bits`), `settle[T](Task[T])` awaits in `Std.HttpHost`, `nativeStoreByte`/`nativeLoadByte` builtins, `Std.Tls` raw-handle calls and `List[tuple]` results (#9738).

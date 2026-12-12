# MSIL on TIR: the instances of async generics (docs/70 phase 4c part 20, D1378)

An instance `Tir.Mono` made of an `async` generic is the `MoveNext` body of the AST copy of the generic that has its types, and its callers call that copy's kickoff, so `NC5771.App::identity[Int]` and the functions that await it lower from TIR. Pinned by `scripts/ci/msil-via-tir/async_generic_instance.l` (an `Int` and a `String` instantiation) and `make selfhost-check`. Prerequisite for skipping AST mono in a package with async generics: synthesise an instance's state-machine class from its `TFnDecl` (D1378).

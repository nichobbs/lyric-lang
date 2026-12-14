# D1417 - MSIL places generic instances from the hoisted package (docs/70 phase 4c part 23)

**Status:** shipped (#10043 and #10044: the "a return while operands are on the evaluation stack" refusals of generic instances)

`Msil.Bridge` runs the await-hoist pass over `mono.pkgs` (`pipeHoistAwaitsReturnsTir`, D504) so that every `await`, `try` expression and `return` evaluates on an empty stack, then places the generic instances in their home package's class from `TirMono.instancesByPackage(mono)`. That function reads the instances package of the monomorphiser's own result, not the hoisted one, so an instance homed in a user package (every instance of a generic the package declares) kept the un-hoisted body: `firstOf([x, y], ok(1)?)` in `viaTry[T]` returned from inside a call whose first argument was still on the stack, and the instance fell back with "a return while operands are on the evaluation stack". The non-generic function with the same body was fine, which found it.

`instancesByPackage` is now given `mono.copy(pkgs = pkgs)`, the hoisted package list. Under `LYRIC_MSIL_TIR_STRICT=1` `hoisted_literal_shape_self_test.l` builds and passes (its `firstGeneric`, `pickGeneric` and `firstGenericAwait` instances were the census's refusals).

`scripts/ci/msil-via-tir/generic_instance_try.l` (registered in `msil-via-tir-e2e.sh`, 7 of 12 functions lowered from TIR, the five generic originals staying on the AST path) checks the output of the AST and TIR builds is the same.

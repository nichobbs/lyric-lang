# D1473: MSIL lowers interface default methods, extern interface `impl` members and module-value initialisers from the typed IR (docs/70 phase 4c, step 1 of the AST-lowering deletion)

**Status:** accepted; implemented. Step 1 of the plan for deleting the MSIL AST body lowering (the MSIL counterpart of D1125): close the paths that were lowered by the AST lowering and that no census entry could show, so that strict mode (`LYRIC_MSIL_TIR_STRICT`, D1317) proves the AST lowering is not used.

## Decision

- **Interface default methods.** The typed IR builds the default of an interface as a member of it (D1419, D1421). `Msil.Codegen` asks for it through `tirTryInterfaceDefaultMsil`, over the seam record methods use, before emitting the `MIDim`. It is counted in the census, so a refusal is an I0004 under strict mode (`iface_generic_methods` and `impl_union` count one more function).
- **`impl` members of an extern CLR interface.** `collectImplEntriesMsil` no longer excludes them from the typed IR seam. The stdlib and the compiler (strict) build with them lowered from the TIR.
- **Module-value initialisers.** D1346 hoisted only call initialisers into `__val_init_<name>()`. `moduleValInitFuncsMsil` now hoists every initialiser of a typed, simply bound value that the pre-scan does not fold into a single `ldc` (string and float literals, operators, list and record literals); the `.cctor` stores the result of a direct call of the hoisted method (`lowerCctorInitMsil`) and builds a folded `Int`, `Bool`, `Char`, `Unit`, string or float literal itself, so neither goes through `lowerExprMsil`. An initialiser the `.cctor` still has to lower with the AST lowering (a pattern-bound value, a non-literal `const`) is counted in the census, so strict mode refuses it. `@asyncLocal` values are a synthesised `new AsyncLocal<object>()`, not user code, and need no typed IR.

## Findings that need no code

- **Protected `func` members.** `lockedProtectedMembers` turns every protected `func` with a body into an `entry` before lowering, so the `PMFunc` arm of `lowerProtectedMsil` is reached only by a body-less one: there is no separate path.
- **Lambdas hosted by a generic closure class.** The AST lowering emits a stub for one whose owner the typed IR took (`tirTakenOwners`); it is real code only when its owner falls back, and the owner's census entry shows that. There is no separate path.
- **`weaveAspectsMsil`** has no caller: the bridge weaves with `pipeWeave`. It goes with the AST lowering.

## Diagnostics the AST lowering emitted that the typed IR does not

- **T0120** (an un-annotated lambda parameter outside a direct higher-order call): the checker already rejects it on every target with **T0231**; the backend copy goes with the AST lowering.
- **T0120** (an operator operand of unknown static type) and **T0121** (a member on an erased receiver): backstops for a type the checker failed to record. The typed IR cannot represent that state (the I0001, I0002 and I0003 gates), so they go with the AST lowering.
- **T0222** (an ambiguous bare enum case) is a name-resolution rule that the JVM backend also implements; it moves to the checker as its own change (same code, every target, a `testdata/reject` case), and the MSIL and JVM copies go then.
- **F0026** (a non-literal expression for a parameter bridged to a .NET delegate): not a language rule; the typed IR refuses the argument with a fallback and the AST path miscompiles it (an `InvalidCastException` at run time). The delegate adaptation of a function value (as the JVM does, D1126) replaces the rule in its own change.

## Verification

`msil-via-tir-e2e.sh`: the new `ifacedefault.l`, `externimpl.l` and `cctor_inits.l` fixtures lower every function from the typed IR and match the AST build's output; the stage-2 build of the compiler and the whole stdlib passes with the new seams.

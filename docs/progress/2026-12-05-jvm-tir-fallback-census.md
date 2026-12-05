# The JVM TIR fallback census over all JVM CI (D1122)

`LYRIC_JVM_TIR_CENSUS_FILE`, `scripts/ci/jvm-fallback-census.sh`, the `jvm-tir-census` action and `scripts/ci/run-ci-job-steps.py` with `scripts/ci/jvm-census-diff.sh` give the inventory D930 asks for before the default flip: every `--target jvm` build of the three `compiler-self-tests-jvm` jobs runs through the TIR path and reports the functions that stayed on the AST path, by reason and family, as a job summary and a `jvm-tir-census-<job>` artifact (the file of every build and the aggregated report).

## The first census

The three `compiler-self-tests-jvm` jobs and the eight smaller jobs with a JVM step (`closure-zero-overhead-jvm`, `jvm-line-numbers`, `stdlib-builds`, `crosspackage-and-codegen-tests`, `e2e-cli-tests`, `ecosystem-tests`, the JVM steps of `compiler-self-tests-dotnet-a` and `-b`), run through `run-ci-job-steps.py` with the switch on, on the tree of this change with its lowering work (the numbers of the run before it, on the same corpus, were 8899 of 10163 and 3712 of 4056):

Counts are functions per reason: programs summed over every build of the three jobs and the eight smaller ones, bundled packages once per package.

### Programs (the user package of each build) - 12330 of 14096 functions lowered from TIR

| Count | Reason | Owner |
|---:|---|---|
| 444 | no TIR body | 3c (Tir.Mono, builder) |
| 280 | an impl method of an interface method with contracts | 3c (clauses of an interface of another file or package, #9737) |
| 65 | a for loop over Int | 4b part 8 |
| 33 | an intrinsic operator | 4b part 8 |
| 29 | a local of type #N[Int] | 4b part 8 |
| 23 | its descriptor differs from the AST lowering's | 3c (Tir.Mono, builder) |
| 20 | a conversion | 4b part 8 |
| 18 | a parameter of type #N[Int] | 4b part 8 |
| 17 | builtin String.indexOf | 4b part 9 (host and builtin tail) |
| 17 | an argument of type Unit, which the AST lowering keeps as a value (D271) | 4b part 8 |
| 15 | builtin slice.toArray | 4b part 9 (host and builtin tail) |
| 15 | a call of a generic method through an interface | 3c (Tir.Mono, builder) |
| 14 | a pattern binding of type Unit, which the AST lowering keeps as a value (D271) | 4b part 8 |
| 13 | a cell of a type with no array form | 4b part 8 |
| 13 | a Unit parameter | 4b part 8 |
| 12 | builtin Char.toInt | 4b part 9 (host and builtin tail) |
| 12 | a host call argument of type extern an array, pointer or by-reference type[Int] | 4b part 9 (host and builtin tail) |
| 11 | a for loop pattern | 4b part 8 |
| 11 | a String operator with an operand of type Int | 4b part 8 |
| 10 | a result of type #N[Int] | 4b part 8 |
| 10 | a copy of an array of arrays | 4b part 8 |
| 8 | an overloaded function | 3c (Tir.Mono, builder) |
| 8 | a for loop over extern java.lang.Iterable | 4b part 8 |
| 7 | builtin Long.toByte | 4b part 9 (host and builtin tail) |
| 7 | an operator on Int range 0 ..= 3 | 4b part 8 |
| 7 | a copy of a record with an array field | 4b part 8 |

### Bundled packages (the standard library and dependencies) - 4108 of 4595 functions lowered from TIR

| Count | Reason | Owner |
|---:|---|---|
| 178 | no TIR body | 3c (Tir.Mono, builder) |
| 89 | an impl method of an interface method with contracts | 3c (clauses of an interface of another file or package, #9737) |
| 42 | an overloaded function | 3c (Tir.Mono, builder) |
| 16 | a copy of a record with an array field | 4b part 8 |
| 9 | a host call result of a byte, char or array type | 4b part 9 (host and builtin tail) |
| 8 | a parameter of type #N[Int] | 4b part 8 |
| 7 | builtin Byte.toLong | 4b part 9 (host and builtin tail) |
| 7 | an argument whose representation is not the destination's | 4b part 8 |
| 6 | a call of a function the code generator does not know: Ui.Widgets::element[Customers.Edit.Logic::Msg](WidgetKind,List[Prop],List[Handler[Msg]],List[View[Msg]]) | 3c (Tir.Mono, builder) |
| 5 | builtin Long.toByte | 4b part 9 (host and builtin tail) |
| 4 | builtin nativeNullPtr | 4b part 9 (host and builtin tail) |
| 4 | a parameter of type Customers.Domain::CustomerId | 4b part 8 |
| 4 | a local of type #N[Int] | 4b part 8 |
| 4 | a conversion | 4b part 8 |
| 3 | a result of type #N[Int] | 4b part 8 |
| 3 | a global read of Grpc::GrpcServer::host, which is not a val of the unit | 4b part 9 (host and builtin tail) |
| 3 | a field assignment of OTel.Types::Span | 4b part 8 |
| 3 | a call of a function the code generator does not know: Ui.Diff::resolveLazy[Ui.Session::SessionMsg[Ui.Host::NoMsg]](View[Msg],View[Msg]) | 3c (Tir.Mono, builder) |
| 3 | a call of a function the code generator does not know: Ui.Diff::resolveLazy[Ui.Session::SessionMsg[Review.Logic::Msg]](View[Msg],View[Msg]) | 3c (Tir.Mono, builder) |
| 3 | a binding of type Customers.Domain::CustomerId | 4b part 8 |
| 3 | a String operator with an operand of type Int | 4b part 8 |
| 2 | builtin String.indexOf | 4b part 9 (host and builtin tail) |
| 2 | builtin Char.toInt | 4b part 9 (host and builtin tail) |
| 2 | an argument of type Customers.Domain::CustomerId | 4b part 8 |
| 2 | a host call argument of type extern an array, pointer or by-reference type[extern java.lang.Object] | 4b part 9 (host and builtin tail) |
| 2 | a global read of Grpc::GrpcServer::reflectionEnabled, which is not a val of the unit | 4b part 8 |

`no TIR body` and the unknown calls are `Tir.Mono` instances the builder or the instance placement do not produce (a generic at a generic argument, a nested instance key, `Std.String::substring` overloads, `makeTypedArray1__JTrustManager`); `an impl method of an interface method with contracts` is an `impl` of an interface of another file or package, whose clauses the builder does not see yet (D1032 reads only a same-file interface: its restored-interface form is phase 5), so the code generator keeps the AST body.

## What the on/off diff found and this change fixes

Running every step of the three jobs with the switch off and on and comparing the statuses (`jvm-census-diff.sh`) found the regressions no fixture covered:

- a `Float` or `Double` range pattern compared as `int` (a `VerifyError`); `Std.Environment.args()` (the AST path intercepts `hostGetCommandLineArgs` at the call site, the TIR path called the kernel body, which panics); `slice(start, end)` had no bounds check; `s[i]` did not reject a surrogate half; `xs[i] += f()` read the element before `f` ran (arrays and lists, and an `inout` parameter's compound assignment, new);
- a `try` expression behind another operand left a value on the stack at its handler (`J008`): `Lyric.Tir.AwaitHoist` now treats a block holding a `try` like an `await` and the JVM runs it for `try` only (`pipeHoistTriesTir`);
- `newListWithCapacity(<expression with a branch>)` put an uninitialized object on the stack at a branch target (a `VerifyError` in `lyric-web`); a scope's exception path joined its unfinished tasks instead of `shutdownNow` (a hang in `async_spawn_self_test.l`);
- a host `byte[]` taken from one host call and passed to another (`in.read(buf.array(), 0, n)`) was copied twice, so the callee filled a copy: every `Std.TcpHost` read returned zeros and no TLS handshake completed.

New lowering in the same change: functions used as values, module vals of other packages, enum cases of other packages, `Unit` bindings in case and record patterns, `println` of scalars, inline range types (`Int range 0 ..= 3`) as their underlying scalar with `CvRangeCheck` for `Int` and `Long` ranges (the panic names the subject the checker recorded: `MiddleEndOptions.rangeSubjectsOut` is plumbed per package through `Jvm.Bridge`; a function with an inline range parameter, arithmetic on a range type, a `Double` range and a named distinct type, a wrapper class on the JVM, stay on the AST path: the AST lowering checks a parameter on entry, which a caller that stays on the AST path relies on), overloaded functions through their per-arity registration. `LYRIC_JVM_VIA_TIR_SKIP=<names>` keeps the named functions (`name`, `<package>.<name>`, `<package>.`) on the AST path, which is how the `Std.TcpHost` regression was bisected.

## Left

`closure-zero-overhead-jvm` counts boxing calls over the whole jar; with both paths on, the jar holds the closure classes the AST path emitted for a function the TIR path replaced as well as the TIR ones (3 + 3 against a budget of 3), so the flip (D1123) must drop the dead classes or the deletion (D1125) must come first (#9735). `CvRangeCheck` and the named distinct types (wrapper classes on the JVM) are #9736; an `impl` of an interface of another file or package, which has no inherited clauses on TIR yet, is #9737. The `Cross-package collision` self-test failed on the TIR path only (a call on a concrete type spliced the interface's default argument rather than the impl member's); D1040 fixes it in the builder.

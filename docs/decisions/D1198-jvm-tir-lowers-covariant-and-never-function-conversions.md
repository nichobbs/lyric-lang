# D1198 - JVM TIR lowers the covariant and `Never`-function conversions and names the kind of one it cannot

**Status:** shipped

"A conversion" was one census reason for every `ConvKind` the JVM TIR lowering did not handle (32 functions in the corpus census), which hid what was left. `Jvm.TirLower.lowerConvert` now lowers `CvCovariant` (a value used at the same generic type with other type arguments: the JVM erases type arguments, so it is the same value, as `covariant_conversion_self_test.l` documents) and `CvNeverFn` (a function value whose result is `Never` used at another result type: it never returns, so the conversion changes the type only) as the value of their operand, and every other unhandled kind fails with "a conversion of kind <Kind>" (`convKindName`), so the census ranks them. What remains is `CvCallback` (a closure passed as a C callback, 10 functions in `extern_callback_self_test.l`), a native-oriented conversion with no JVM representation to lower to; the remaining kinds (`CvToSlice`, `CvToList`, `CvClosureAsPointer`, `CvLongToNat`, `CvUserdataSlot`) did not appear in the census sample.

Pinned by `scripts/ci/jvm-via-tir/convs.l` in `jvm-via-tir-e2e.sh` (8 of 8 functions lowered from TIR, output identical to the AST path). `covariant_conversion_self_test.l` goes to 28 of 28 functions lowered from TIR.

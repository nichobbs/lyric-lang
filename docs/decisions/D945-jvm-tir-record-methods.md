# D945: record-body methods are lowered from TIR on the JVM (docs/70 phase 4b, slice 13)

Status: accepted; shipped. Slice 13 of the plan of D930. (D945 was reserved for a method attempt part 1 withdrew; this is the slice it was waiting for.)

## Decision

A method declared in a record's body is an instance method of the record's class: `this` in slot 0, the other parameters in the descriptor, flags public and not static. Its TIR is a `TFnDecl` whose key is `Pkg::Type::name(P1,P2)` and whose first parameter is the receiver, so `Jvm.TirLower` gains `tirMethodKey` (the key of a type-body method; an `impl` member's key carries `$impl` and is not read) and `lowerTirFunctionAs(env, fn, name, isMethod)`: with `isMethod` the first parameter takes slot 0 and is left out of the descriptor.

A call of a method is `XCall(Direct(sym, []))` with the receiver as its first argument. The linkage table answers it through `TirLookups.method`, keyed by the code generator's own `<jvm class>#<method>` registry (`registerInstanceSig`, the same key `lowerMethodCall` uses on the AST path), and the callee is marked `isInstance`: the lowering emits `invokevirtual` with the receiver on the stack and checks that the receiver's record class is the callee's owner. Methods with `out`/`inout` parameters (registered as place references) are not answered, so they fall back.

The seam is `tirOrAstMethod`, applied to `baseRec.methods` after `lowerRecord` in `codegenPackageInto`, so `lowerRecord` and `lowerRecordMethod` are untouched and a method lowered from TIR and one lowered from the AST call each other. The descriptor check of D930 item 2 applies. Generic records, `impl` members and interface methods stay on the AST path (later slices); census labels are `Record.method`.

## Verification

`scripts/ci/jvm-via-tir/methods.l` (a method reading fields, calling its siblings, building a record, mutating a `var` field of a `ref record`, taking a record argument) is built both ways by `jvm-via-tir-e2e.sh`; all seven functions are lowered from TIR.

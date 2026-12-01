# D934: records are lowered from TIR on the JVM, through the code generator's layouts (docs/70 phase 4b, slice 3)

Status: accepted; shipped. Slice 3 of the plan of D930; first user of the erasure markers of D931.

## Decision

1. **The code generator owns layout, as on native (D520 slice 5).** `TirLowerEnv.lookups` (`TirLookups`) answers three questions from the code generator's registries and the lowering never answers them itself: the invocation of a function (`callee`, the `JvmFuncSig` registry, unchanged), the fields of a class by JVM name (`layout`, from the `caseFields` registry that `lowerRecord` and the field reads of the AST lowering also use), and whether a class is an opaque type (`isOpaque`, which keeps field access on the AST path's accessor methods). The class of a record is read from the DefPath key `Pkg::Name` of its symbol (`Pkg/Name`), and only a record the unit's own `TSymEntry` marks as one is lowered; a record of another package, a union, an enum or an opaque type is a fallback.

2. **A value of a record type has the class as its JVM type, and `Object` once the type has arguments**, which is how every descriptor of the AST lowering spells a generic application. A field read, a copy and a field assignment cast an `Object` receiver to the class first (the type on the node says it holds); a value stored in a field whose registered type is a class is cast to it (`adaptTo`), so the two paths agree on the descriptors they call each other through.

3. **Construction and `.copy` spill every field value to a temporary before `new`/`dup`**, so no branch target falls between `new` and the constructor call (the stack-map frame pass cannot describe an uninitialised object across a frame point); `.copy` reads the unchanged fields of the base from a temporary, after the updates ran in source order. An assignment to a `var` field evaluates the receiver before the value and ends in `putfield`; a compound assignment to a field stays on the AST path.

4. **`CvErase` and `CvUnerase` (D931) are lowered**: `CvErase` boxes a primitive (`LBoxInt` and its kin) and leaves a reference alone; `CvUnerase` casts to the boxed class and unboxes a primitive, or casts to the class of a reference type. The bridge runs `pipeEraseTir` on the unit's TIR before lowering.

## Verification

`scripts/ci/jvm-via-tir/records.l` (construction, field reads, nested records, `.copy`, assignment to a `var` field of a `ref record`) is built both ways by `jvm-via-tir-e2e.sh`, with the same output and every function lowered from TIR.

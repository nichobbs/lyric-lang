# D1493: a restored generic body that reads an opaque type's field is carried, and the typed-IR lowering reports T0167 at the access (docs/70 phase 4c part 35)

**Status:** accepted; implemented. Follows D1492 (the carry of restored dot-named generic functions), D177 and #8187; covers the `inout`/`out` shapes of D1491.

## Context

D1492 held back a dot-named generic body that reads a field of an opaque type, to keep the AST lowering's T0167 (#8187, docs/01: a generic function specialised in another assembly "cannot read its fields, which is T0167 at the access"). Only the AST lowering reports T0167, and the AST lowering is deleted in step 3, so holding the body back would leave every build with I0004. A non-dot-named generic reader (`readOpq[T]`) was already stopped by `Tir.Mono` as M0007, an internal invariant that must not reach a user. A restored generic opaque type as a call result (`mk(3): Opq[Int]`) was refused in strict mode ("a call result of type OgLib::Opq[Int]"): its layout names no fields, so it was taken for unknown.

## Decision

1. **The body is carried (dot-named or not).** The writer no longer drops it.
2. **A restored generic opaque type has a layout that names the type and no field** (`foreignGenericOpaqueMsil`, `TirGenericRecord.foreignOpaque`): the generic class its declaring assembly reified (D177), instantiated by name, so `Opq[Int]` is a type of the typed-IR lowering as a result, parameter and receiver.
3. **A field read through it is T0167 at the access** with the AST lowering's text. The refusal carries a code marker (`opaqueFieldReason`) and strict mode reports it as T0167, not I0004 (`addTirStrictDiagnosticsMsil`). A type of the same project or assembly has real fields and is read as before; the JVM and native read through accessors and build and run the carried body.
4. **The verifier does not judge a field read of a type whose entry holds no fields** (`fieldsNotLoaded`, for `XField`, and for the field reference of a place): an imported opaque type's entry has none in the consumer (#10004), so M0007 never reaches a user for this shape on any target.

## Verification

- `generic-opaque-restored-e2e.sh`, with and without `LYRIC_MSIL_TIR_STRICT=1`: the restored generic opaque result through a non-generic wrapper (3), T0167 for the dot-named reader and for the non-dot-named `readOpq`, the one-project case (3 and 4), and on the JVM both carried readers print 3.
- `msil-via-tir-restored-byref-e2e.sh` (D1491's fixture, `Box.set` with an `inout` receiver, `Box.take`/`takeOut` generics with `inout` and `out`, at `Int` and `String`) and `inout-receiver-e2e.sh` in strict mode: the D1492 carry covers them.

# D905: the native TIR lowering lays out foreign records and takes buffer arguments to generic instances

Status: accepted (docs/70 phase 4a, part 12; D520 slice 61).

## Decision

The GPU, window, text and draw examples of the native fallback report (#8613) fell back on the C structs of the binding libraries and on the buffers they pass through `Result`. Three fixes, validated by `scripts/ci/gpu-examples-e2e.sh` on lavapipe (every golden image identical).

- **A `foreign record` with plain fields is a by-value record like any other.** The code generator kept every foreign record off the TIR path because `NRecInfo.fieldCallbackTys` is non-empty for them, but it has an entry per field (`None` for a plain one): the test is now `recHasCallbackField`, whether any entry is a callback. A foreign record with a callback-typed field still stays on the AST path: its construction stores the address of a global trampoline for the declared callback type (`adaptForeignFieldValue`), which the TIR lowering has no counterpart of yet (tracked in the part 12 inventory on #8613).
- **`NativePtr[R]` where `R` is a by-value record** is a pointer to the record's struct, as it is on the AST path, and a `NativePtr` in one spelling read as another (`NativePtr[Byte]` as `NativePtr[WGPUDescriptor]`, a `CvFromHost` conversion) is the same address.
- **`buffer[T]` is an argument of a generic instance** (`Result[buffer[Int], String]`): `registerTirInstances` knew tuples, slices, lists and maps as instance arguments but not the built-in buffer (D899).

The conversion fallbacks name the conversion kind and both types (`a conversion (from host) from ... to ...`), so a report names what to lower.

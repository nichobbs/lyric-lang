# D1051: the JVM TIR lowering covers host calls with `Char` and `Byte` values and reads of public host fields

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

`lowerHostCall` no longer refuses a host argument or result that is a `Char` or a `Byte`, and a read of a host property or field lowers from TIR.

- **Arguments.** A `char` is passed as it is (it widens to an `int`, `long` or `double` parameter by the JVM's own rules); a `Byte` is already the unsigned value in an `int` and widens to an `int` parameter masked. This is what the AST path does.
- **Results.** A `char` is checked not to be a surrogate half by the `__lyricFfiChar` helper, as a `Char` is a Unicode scalar value (docs/01 section 2.1, #8225); a `byte` is masked to the unsigned value. Both are applied where the host value enters Lyric, in `guardHostResult`, for a method call and for a field read.
- **Fields.** The JVM's host metadata knows no properties, so `HMFieldGet` and `HMPropertyGet` both resolve to a public field of the class or of a superclass (`TirLookups.hostField`, `Jvm.AutoFfi.findHostField`): `getstatic` for a static field, `getfield` on the receiver otherwise. A field the metadata does not resolve, a receiver passed `out`, and a type that is not the node's representation each fall back with their reason.
- **Still on the AST path:** a host array, which is slice representation and belongs to D991, and a field or property assignment (`HMFieldSet`, `HMPropertySet`) and an indexer.

The fixture `scripts/ci/jvm-via-tir/hostmembers.l` runs through both paths in `jvm-via-tir-e2e.sh`.

# D1081: the JVM TIR lowering covers `array[N, T]` of a primitive element as the typed Java array

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

An `array[N, T]` whose element is `Int`, `Long`, `Float`, `Double`, `Byte`, `Bool`, `Char`, `UInt`, `ULong` or `Nat` is the typed Java array of D167 (`int[]`, `long[]`, `float[]`, `double[]`, `byte[]`, `boolean[]`, `char[]`), in a descriptor and at runtime, as in the AST lowering. It lowers from TIR:

- a literal is `new T[n]` with each element stored at its index (a value the erasure pass marked `CvErase` is stored unboxed, the typed array has no `Object` slot);
- an element read is the array load for the element type, a `Byte` masked to the unsigned value; an element write is the array store; the index must be an `Int` (another integer type keeps its fallback until the range check of its narrowing is lowered);
- `a.length` is `arraylength`; `for x in a` is an index loop;
- `XArrayCopy` is one `Arrays.copyOf` (a primitive has no identity, so it is the whole value copy) and `XZeroValue` of a known length is `new T[n]`;
- the integer literals of a `Byte` (its low eight bits) and of a `Nat` lower.

An array of any other element (the `ArrayList` form, whose value copy goes through the element's own copy), a compound assignment to an element and an unsized or value-generic length keep their fallbacks.

The fixture `scripts/ci/jvm-via-tir/arrays.l` runs through both paths in `jvm-via-tir-e2e.sh`.

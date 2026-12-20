# D988: calls of host methods and constructors are lowered from TIR on the JVM (docs/70 phase 4b, slice 25)

Status: accepted; shipped for methods and constructors with plain argument and result types. Slice 25 of the plan of D930.

## Decision

A `Callee.Extern` of kind method or constructor names the member by the host class, its name, and its parameter and result types as Lyric types. The JVM descriptor is not derived from those (a Java `short`, `Object` or overloaded parameter would not survive the round trip); it is what the code generator's auto-FFI resolves from the class's metadata for the JVM types of the arguments (`findBestMethod`, `findBestInstanceMethod`, `findBestConstructor` over `Jvm.AutoFfi.loadClass`), exposed to the lowering as the `TirLookups.hostMember` lookup (a `TirHostMember`: the owner class, the method's own parameter and result types, `isStatic`, `isInterface`). The lowering lowers the receiver and the arguments, casts a reference to the parameter's class when it differs, widens a primitive by the JVM's rules, and calls with `invokestatic`, `invokestatic` on an interface, `invokevirtual` or `invokeinterface`, or `new`/`dup`/`invokespecial <init>` for a constructor, as the AST lowering's `lowerAutoFfi*Call` do. The result must have the representation of the node's Lyric type, or be a reference the node's conversion narrows.

The conversions the builder writes around a host call are lowered where they are identities or casts: `CvFromHost` (a reference narrowed to the node's class), `CvBoxToHost` (a primitive boxed), `CvLiftNullable` (a reference). A `Byte` (masked on every read), a `Char` (checked for a surrogate by `__lyricFfiChar`), an array or a slice (converted between representations), an omitted argument, a generic host method, and a property, field or indexer are not covered and fall back with their reason.

## Verification

`scripts/ci/jvm-via-tir/hostcalls.l` (`Math.max` at `Int` and `Long`, `StringBuilder.new()` and its `append` overloads, `Math.abs`) lowers 5 of 5 functions with the AST path's output. The JVM self-test sweep with the switch on and off gives identical pass counts, and the bundled inventory of D987 falls by the functions whose host calls now lower (`Std.ConsoleHost` 2 of 25 to 12 of 25).

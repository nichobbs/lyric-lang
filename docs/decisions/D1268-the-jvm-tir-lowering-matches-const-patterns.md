# D1268 - The JVM TIR lowering matches const patterns

**Status:** shipped

Extends D1255 (the long tail of strict mode) and docs/46 (const patterns).

`case @WIRE_VARINT -> ...` is a `TpConst` pattern in the TIR: the scrutinee is compared with the value of the named compile-time `val`. `lowerPatTest` did not know the kind ("a pattern of this kind"), which kept `decodeStep` of `lyric-proto` on the AST path in every program that bundles it (`lyric-proto`, `lyric-otel`, `lyric-grpc` and the ecosystem libraries over them).

`testPatConst` pushes the constant through `pushGlobalVal` (the global read `lowerGlobalRead` already did, an imported `val` from its class, a `config` field or a `val` of the unit's package, extracted into a function) and compares it with the scrutinee by the equality a literal pattern uses (`emitPatEquals`, extracted from `testPatLit`: `String.equals`, `lcmp`, `fcmpl`, `dcmpl` or `if_icmpne`).

`scripts/ci/jvm-via-tir/constpatterns.l` (`Int`, `Long` and `String` constants; 4 of 4 from TIR).

# JVM on TIR: const patterns (docs/70 phase 4b part 14, D1268)

`case @NAME` in a match arm lowers from TIR: the named `val` is pushed and compared with the scrutinee as a literal pattern is (D1268). It removes the one fallback of `lyric-proto`'s `decodeStep`, which every program bundling `lyric-proto` (`lyric-otel`, `lyric-grpc` and the libraries over them) counted as a bundled fallback.

Fixture: `scripts/ci/jvm-via-tir/constpatterns.l` (4 of 4 from TIR; `Int`, `Long`, `String` constants).

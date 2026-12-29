# JVM protected and opaque classes are built from the typed IR (#8894, D1624)

The JVM backend builds protected and opaque classes, their field layouts and the opaque-class set from the typed IR's type declarations instead of the AST. A per-value class of a value-generic protected type is the declaration instantiated with its values.

Still on the AST, for the following slices: method descriptors and the signature registry, and the alias and extern-name maps.

Test: `lyric-compiler/jvm/tir_headers_jvm_self_test.l`.

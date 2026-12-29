# JVM record and union classes are built from the typed IR (#8894, D1623)

The JVM backend builds record, exposed record and union classes, and the field layouts bodies are lowered against, from the typed IR's type declarations (restored packages: their interfaces) instead of the AST. The emitted `.class` files of `lyric-stdlib`, `examples/ui-customers`, `lyric-mq`, `lyric-resilience` and `lyric-conformance` are byte-identical to the previous compiler's.

Still on the AST, for the following slices: protected and opaque layouts, method descriptors and the signature registry, and the alias and extern-name maps.

Test: `lyric-compiler/jvm/tir_headers_jvm_self_test.l` (in `scripts/ci/jvm-generics-self-tests-batch.sh`).

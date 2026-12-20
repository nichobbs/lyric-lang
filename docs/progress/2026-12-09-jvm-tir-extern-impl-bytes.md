# JVM on TIR: calls of host-interface `impl` members and `slice[Byte]` against `byte[]` (docs/70 phase 4b part 15, D1301)

An overloaded member of an `impl` of a host interface (`java.util.zip.Checksum.update`) is found by its registry count, and a slice of a primitive is copied into the host's typed array at the call (and boxed back on return). Pinned by `scripts/ci/jvm-via-tir/externbytes.l`: 2 of 2 functions from TIR, 0 of 2 before. Clears `iface_dispatch_jvm_self_test`'s `passPrimitiveSliceParam` fallback of the compiler self-test census.

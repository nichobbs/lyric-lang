# JVM on TIR: carried generic instances follow their consumer's contract policy (docs/70 phase 4b part 15, D1272)

The JVM bridge passes `pipeCarriedProvider` the manifest's contract switch and the per-package release flags (D1290's `releaseByConsumer`), so an instance specialised from a restored package's carried body is elaborated with the policy of the package it is placed in. Covered by `scripts/ci/release-contracts-e2e.sh` on the JVM.

Census on a fresh main (stage-1 build, 2026-12-09), `scripts/ci/jvm-via-tir-e2e.sh`: every fixture passes. `unitgeneric`'s `Id.apply` still falls back: it is an `impl` method with its own type parameter, whose TIR body is the instance `apply[Int]` (descriptor `(I)I`) while the interface dispatches the erased `(Object)Object` method, so #9889's whole-path copy names did not clear it. Lowering the erased method from TIR is open.

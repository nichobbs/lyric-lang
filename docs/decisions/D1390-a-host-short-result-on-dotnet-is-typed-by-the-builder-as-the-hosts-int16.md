# A host `short` result on .NET is typed by the TIR builder as the host's `Int16` (docs/70 phase 5b part 4, D1390, #9977)

## Context

The checker leaves a host member result it cannot give a Lyric type unchecked on purpose, among them the primitives Lyric has no type for (`Int16`, `UInt32`, `Single`, ...: `isHostObjectElem`). On the JVM the TIR builder types such a call itself from the host's metadata, as `extern java.lang.Short` for a `short` (D1324), and an operator beside an `Int` widens it (D1373). On .NET the builder's host-call typing (`hostChainResult`) accepted the boxed class names of the JVM and `System.Char` but not `System.Int16`, so `Int16.Parse(s) + 1`, `Int16.Parse(s) < 100` and `3 * Int16.Parse(s)` reached the builder untyped and ended in `I0002 ... the checker gave no usable type for an expression the checker could not type: <error>` (#9977).

## Decision

`hostChainResult` types a host call that answers `System.Int16` as `extern System.Int16`, the host's own class, as it does for the JVM's `java.lang.Short`. The operand widening of D1373 (`widenHostBoxOperand`, already written for `System.Int16`) then applies on both targets. The other narrow host integers (`SByte`, `UInt16`, `UInt32`, `UInt64`) differ in sign extension and stay unchecked until each has its own widening and fixture.

## Consequences

`scripts/ci/msil-via-tir/host_short_op.l` pins the three forms on .NET, beside `jvm-via-tir/hostshortop.l`.

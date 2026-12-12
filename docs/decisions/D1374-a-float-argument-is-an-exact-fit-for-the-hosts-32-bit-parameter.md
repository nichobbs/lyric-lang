# A `Float` argument is an exact fit for the host's 32-bit parameter (docs/70 phase 5b part 4, D1374, #9970)

## Context

`Math.abs(x)` over a `Float`, `Math.round(2.6f32)` and `Math.max(x, y)` built a call to the `double` overload on the JVM (and `Math.Abs(x)` on .NET), so the call node's result type (`Float`, the checker's) disagreed with the callee's (`Double`) and the I0003 verifier refused it. The overload scorer in the builder (`scoreOverload`) drops or under-ranks the `float` overload: the JVM signature names a `float` parameter `java.lang.Float`, which no conversion of a Lyric `Float` reaches, and on .NET the `Single` parameter is reached only by `CvBoxToHost`, which scores nothing, below the language's widening to `Double`.

## Decision

A Lyric `Float` passed for the host's 32-bit parameter is an exact fit. On the JVM the parameter is the argument's own type (the JVM's `Float` is 32 bits, no conversion); on .NET the parameter stays `System.Single` and keeps its `CvBoxToHost` narrowing, ranked as an exact fit. The `float` overload therefore beats the widening to `double`, as the host's own resolution has it.

## Scope

Pinned by `scripts/ci/jvm-via-tir/hostfloat.l` and `scripts/ci/msil-via-tir/host_float.l`. Native does not use the host overload scorer.

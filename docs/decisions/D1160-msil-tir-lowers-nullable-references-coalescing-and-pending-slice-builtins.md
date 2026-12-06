# D1160: Nullable references, `??` and the slice builtins with operands pending are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 5)

**Status:** accepted; implemented. Extends D1103 and D1147.

## Context

`a ?? b` over a nullable host string (`Environment.GetEnvironmentVariable(n) ?? fallback`, seven functions of the standard library's host seam) was a fallback ("a coalescing operator"), and `String?` had no MSIL type in the TIR lowering. `append`, `concat` and `slice` of a slice copy through a loop, which branches backwards and so needs an empty evaluation stack: a call with operands already pushed (`n + xs.slice(a, b).length`) was a fallback (nine functions).

## Decision

A nullable reference type (`String?`, a class, a concrete list or map, a closed generic class or a host class) lowers to the MSIL type of the reference (`null` is its absent value, as on the AST path); a nullable scalar, boxed there, has no MSIL type here yet. `CvLiftNullable` of a reference is the operand itself. `a ?? b` over such a left operand is `dup`, `brtrue`, `pop`, then `b`. The slice builtins copy with one `Array.Copy` call instead of a loop, so they lower with any operands on the stack.

## Verification

`scripts/ci/msil-via-tir/coalesce.l` and `slicepending.l`; output identical to the AST build, every function lowered from TIR.

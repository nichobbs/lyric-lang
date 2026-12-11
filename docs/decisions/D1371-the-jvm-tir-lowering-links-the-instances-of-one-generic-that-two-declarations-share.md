# D1371: the JVM TIR lowering treats instances that share a head as one function (docs/70 phase 5b part 4, #9931)

**Status:** accepted; implemented. Extends D1257 (instance names) and D1237/D1238 (carried boundary checks).

## Problem

A carried generic over a generic type with an `invariant:` (`newTank[T]` returning `Tank[T]`) reaches two construction checkers named `__lyric_checked_Tank`: the declaring package's own, called where its body constructs the record (key `CarryLib::__lyric_checked_Tank(Tank[T])`), and the one the consumer writes from the interface's recorded clauses for the public boundary (`CarryLib::__lyric_checked_Tank(Tank)`, `planCarriedChecks`). `Tir.Mono` makes an instance of each at `[String]`: two functions with one name, one head (`CarryLib::__lyric_checked_Tank[String]`) and one arity. The AST lowering has one copy under that name, so `tirTryFunction` found two candidates, the descriptors agreed and the function stayed on the AST path as `an overloaded function`, and `buildTirLowerEnv` counted the name twice and left every call of either instance without a callee.

## Decision

Instances of one head and arity are one function under the AST name: `buildTirLowerEnv` counts them once, so a call of either links to the one copy, and `tirTryFunction` lowers the first in key order (`oneOfSameHead`). Functions that are not all instances of one head, and instances of different heads (types of one short name, #9879), are told apart as before. The instances are the same generic at the same type arguments and check the same clauses, so the choice does not change what runs. `an overloaded function` leaves `strictTolerated`; `LYRIC_JVM_VIA_TIR_TRACE=1` lists the candidates of a function that still is one (`overload trace`).

## Census

The carried-generic suite under `lyric test --target jvm` (`scripts/ci/jvm-via-tir/carrytank`): before, the test package's unit listed `an overloaded function x 1` (`__lyric_checked_Tank__String`); after, none. The calls of the checker from the application's unit still fall back with `a call of a function the code generator does not know` (the AST copy of the checker is registered in another package), which is the registry work of 4b part 19.

## Verification

`scripts/ci/jvm-via-tir/carrytank/` in `jvm-via-tir-e2e.sh`: the library is built first, the application and its test package use the carried generics, the test passes and the census has no overloaded-function line.

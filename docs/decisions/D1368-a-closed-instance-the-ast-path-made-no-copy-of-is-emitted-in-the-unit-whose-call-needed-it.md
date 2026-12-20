# D1368: a closed instance the AST path made no copy of is emitted in the unit whose call needed it (docs/70 phase 4b part 19, #9916)

**Status:** accepted; implemented. Corrects the closed-instance half of D1360 (the erased instances at a member's parameters are unchanged).

## Problem

D1360 emitted every closed instance of the declaring package's generics that the AST path had no copy of, in the declaring unit. The CI census of its branch showed two faults: a unit cannot lower an instance at another package's types (`unwrapResult[Storage::StorageBucket,...]` in `Std.Core`: J0010 in the ecosystem suites), and it emitted hundreds of instances nobody called (`mapGet[String,Int]` in `Std.Collections`, whose callers are lowered inline) that then failed to lower ("a call of a function the code generator does not know" for the host `tryGetValue[String,Int]`).

## Decision

A closed instance is emitted when a call needs it. `closedInstanceFallback`, tried after the registry and the overload lookup have failed, answers a static method of the calling unit's own class under `__erased_<head>` (typed from the instance's signature, which every unit holds) and records the instance in `TirCensus.demandedInstances`. `tirOnlyFunctions` lowers the demanded instances into the unit's class, repeating until no lowering demands another. An instance with no body (a host function), one of an overloaded set (the AST path's, #9931) and the erased instances at a member's parameters (which D1360 still emits in the declaring unit, none of them naming another package's type) are left as they were. `matchedInstances` and `hasAstCopy` are gone: whether an AST copy exists no longer decides emission, only that every other lookup failed.

## Verification

`propagate_ctor_operand_self_test` lowers 80 of 80 functions on the JVM; `erasedinst`, `funcinst`, `overloads` and `maps` keep their census counts and outputs; the `Std.Collections` map instances are no longer fallbacks (`maps.l` and `fixed_array_self_test` print no bundled fallback), and `lyric-conformance` passes on the JVM.

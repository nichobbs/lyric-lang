# D1690 - `Tir.Mono` writes the members of a value-generic protected type once per length (#10574)

**Status:** accepted; implemented. Supersedes D1420's lowering under a bound value; extends D178 and D1262.

## Problem

On dotnet and the JVM the AST middle end makes a class per length of a value-generic protected type (`Ring[3]` is `Ring__V3`, D178), while the typed IR holds one generic body per member. Each backend substituted the value while lowering that body for a class. That is after monomorphisation, so a value-generic function called inside a member was only demanded at the member's unsubstituted length: the instance could not be lowered (I0004 on dotnet, J0010 on the JVM), and the class's member called a function that did not exist.

## Decision

The bridges give `Lyric.Tir.Mono` the per-length classes the middle end made (`Lyric.Pipeline.pipeValueProtectedClasses`). For each class, mono copies every member of the protected type as a member of the class (`Pkg::Ring__V3::push(..)`): the owner's value parameters read as the class's values, in types and as values, and its type parameters are kept and renumbered. Callees inside a copy are then at known lengths and instantiate like any other. The generic member keeps its symbol entry, which call sites still name, and has no body; a backend links a call to the class its receiver names.

The MSIL and JVM lowerings lower the copies as ordinary members. `valueBinding`, `tirTryProtectedMemberAt` and `perValueClass` are deleted, and the rule that a value parameter must follow the type parameters, or be the only one, goes with them. Native is unchanged: mono already specialises these types there.

## Verification

`value_generic_protected_self_test.l` on dotnet, the JVM and native: members passing their arrays to value-generic functions, a type over a type and a length, two value parameters, and a value parameter ahead of a type parameter.


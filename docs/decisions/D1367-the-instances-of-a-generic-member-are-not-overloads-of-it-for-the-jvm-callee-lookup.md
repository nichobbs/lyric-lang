# D1367: the instances of a generic member are not overloads of it for the JVM callee lookup (docs/70 phase 4b part 19, #9916)

**Status:** accepted; implemented. Extends D1260 and D1261 (methods overloaded by parameter count are registered once per count) and D1283 (a generic member stays one erased member beside the instances a call through an interface asked for).

## Problem

`impl Echo for Label { func id[V](self: in Label, x: in V): V }` is one erased method `Label#id`. A call of `Echo.id` through the interface makes `Tir.Mono` instantiate the member (`Label::$impl[Int](Echo)::id(Label,V)`), and `tirMethodKey` reads that key as the member `id` of `Label` again. The unit then saw one name twice, took it for an overloaded method (`dupMethods`), and refused every direct call `l.id(8)` ("a call of a function the code generator does not know").

## Decision

`buildTirLowerEnv` leaves out of the duplicate count the members that have no type parameters of their own and share their owner, name and arity with a member that has some: they are instances of that generic member, which the AST path's one erased method serves.

## Verification

`scripts/ci/jvm-via-tir/implgenericmember.l` (in `jvm-via-tir-e2e.sh`): direct calls at `Int` and `String` and a call through the interface, every function from TIR (2 of 3 before), output identical to the AST build. `generic_interface_self_test` lowers 49 of 49 functions and `interface_method_generic_self_test` 24 of 24 on the JVM (one "a call of a function the code generator does not know" fallback each before).

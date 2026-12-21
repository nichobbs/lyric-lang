# D1555: the per-member layout instances of D1512 and D1520 are removed; the layout-sensitive types of D1525 replace them (docs/70 phase 4c, #10207)

**Status:** accepted. Supersedes D1512 and D1520.

## Context

D1512 (JVM) and D1520 (MSIL) made a member of a generic type that renders a type-parameter value (`toString(self.value)`) a "layout member": a call at closed owner arguments had its own instance function, and the erased member lost its body when no erased code called it. D1525 replaced the approach: a layout-sensitive generic type is a type of its own at an argument whose layout the runtime carrier does not tell, with its own copies of every member (records on both backends in D1539 and D1540, unions in D1546 and D1547). The erased member now runs only at arguments whose layout the erased form tells, so nothing needs the per-member instance or the body-less erased member.

## Decision

1. `Tir.Mono` no longer instantiates a member per owner argument for being a layout member: `isLayoutMember`, `instancesLayoutMember`, `layoutDropSet`, `droppedErasedMember` and `MCtx.memberInstances` are removed. A call of a member at the owner arguments of a type that is a type of its own (`memberOfLayoutInstance`) is unchanged, and `needsLayout` stays: it is what decides which types are layout-sensitive.
2. An erased member keeps its body in the output.
3. The backends no longer treat a member without a body as elided: `isElidedMember` and `tirMemberElided` (JVM and MSIL) and the throwing stub they selected are removed. A member the typed IR holds but did not lower is a fallback, as for any other member.

## Verification

`tir_mono_self_test.l` (the D1512 members test now asserts the erased member keeps its body; the test of an impl member calling a layout member is removed, since the behaviour it pinned no longer exists), `jvm-via-tir-e2e.sh`, `msil-via-tir-e2e.sh` and the native via-TIR e2e print the same text as before for every `layout*` fixture.

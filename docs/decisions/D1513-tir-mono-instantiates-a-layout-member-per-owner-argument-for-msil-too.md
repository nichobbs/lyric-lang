# D1513: `Tir.Mono` instantiates a layout member per owner argument for MSIL too (docs/70 phase 4c, #10179)

**Status:** accepted; implemented. Extends D1512 (the JVM's layout-member instances) and D1320.

## Problem

On MSIL a `UInt` is a CLR `int` and a `ULong` a `long`, the same types as `Int` and `Long`, so a reified `Box[UInt]` is the class `Box<int>` and the erased member `Box.label(self) = toString(self.value)` cannot tell the value was unsigned: `Box(value = 3000000000u32).label()` printed `<-1294967296>` and the largest `ULong` `<-1>`. The lowering gave no diagnostic (the erased member lowers from the typed IR). D1320 does not reach it: it instantiates a member only when it has type parameters of its own, and `label` has only its owner's.

## Decision

The layout-member instances of D1512 (`MCtx.memberInstances`, `mono_layout.l`) are on for every functions-only policy, MSIL's included; native, which instantiates every generic, is unchanged. A call of a member that renders a type-parameter value, at closed owner arguments, is an instance in `__TirInstances` typed at those arguments (`Box[UInt]`), where `toString` sees a `UInt` and boxes it as `UInt32`. The erased member is left without a body when nothing erased calls it, as on the JVM; `Msil.TirLower.tryMethodWith` neither lowers nor counts a member `isElidedMember` finds, and `tirMemberElided` is what the code generator asks before emitting the method of the generic class.

## Scope

Only a builtin `toString` (and the string interpolation that desugars to it) differs between `Int` and `UInt` inside a generic member: the checker rejects `<`, `/`, `%` and `+` on a bare type parameter (T0030, T0033), `==` is the same bit comparison for both, and a `Byte` prints unsigned already. Members of generic unions are unchanged.

## Verification

`scripts/ci/msil-via-tir/layoutmember.l` in `msil-via-tir-e2e.sh`: `Char`, `UInt`, `Byte` and `ULong` through a member, a member calling a member and a record with two parameters, every function lowered from the typed IR, output as specified; the same program runs in the JVM and native scripts (D1512).

# D1557: a layout-instance type implements a generic interface at its closed arguments (docs/70 phase 4c, #10207)

**Status:** accepted and implemented. Completes item 5 of D1525, which deferred generic interfaces on instance types.

## Decision

A generic record or union at a layout-divergent argument (`Box[UInt]`) that has an `impl[T] Holder[T]` block implements `Holder[UInt]`:

- dotnet: the instance class carries an `InterfaceImpl` row against a TypeSpec of the interface at the block's arguments, with methods typed at those arguments. The CLR matches the slots by name against the substituted signatures, as it does for in-bundle generic `impl`s on a reified generic.
- JVM: the interface is one erased interface, so each member gets a bridge of the slot's own descriptor that narrows each argument to the member's type (`checkcast` or unbox) and boxes the result.

The rejected alternatives were to erase the slot for instance classes (boxes layout-divergent values on every call and gives instance and shared types different slots) and to keep refusing the combination.

## Unchanged

Two `impl` blocks of one generic interface at arguments that share a runtime carrier (`Holder[Int]` and `Holder[UInt]` on one type) are still the error T0244 (D1525): the CLR and the JVM see one interface.

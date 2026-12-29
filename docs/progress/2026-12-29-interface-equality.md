# `==` on interface values uses the value's own equality (#10440, D1647)

Two interface values are equal when they hold the same concrete type and that type's `==` says so. The JVM already
did this; .NET compared references and failed with `I0004` on a generic interface, and native refused the operator.

- The typed IR marks interface symbols (`TSymEntry.isInterface`).
- MSIL calls `Object.Equals` on two interface values.
- Native: every interface vtable ends with an equality slot (null for a type that compares by identity), and a
  synthesised `__iface.<I>.eq` compares vtables and then calls it. A structural instance of a generic record now
  compares field by field as an element or implementer. The vtable layout changed, so `nativeAbiVersion` is 2.

`record_semantics_self_test.l` covers it on all three targets.

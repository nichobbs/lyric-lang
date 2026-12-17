# D1483 — The MSIL typed-IR lowering registers every generic interface of the unit as a type

**Status:** shipped

Strict mode refused `GenericInterfaceSelfTest.Doubler2.twiceOf`, a default method of a generic interface, with "a parameter of type Doubler2[param(...)]": the receiver's type is the instantiation of the CLR interface by name, which `msilTyOf` builds only for an interface in the unit's `genericIfaces` table, and the table was filled only from a method that is called through the interface slot (D1299). `Doubler2` has no such call, so it was not a type of the unit.

**Decision.** The code generator registers each generic interface of the unit when it scans the interface methods, whether or not a method of it is called through the slot. The table also gives the type of a value, so the registration is additive: a function that named such a type was refused before, and a call through an interface that has no method entry still has no `genericMethods` entry and stays refused.

**Tests.** `generic_interface_self_test.l` builds in strict project mode.

# D1108: the vtable of a generic `impl` instance names the TIR instances of its members

Status: accepted (docs/70 phase 4a, #8613; step 2c of deleting the AST path; follows D1047, D1048 and D1077).

## Decision

The vtable of an instance of a generic record or union that implements an interface through `impl[T] I for R[T]` (#8300) was built by `genericImplVtable`, which specialised the AST generic definition of each impl member through `ensureFnInst`. Whether a member's body then came from TIR depended on which of the AST specialisation and the TIR instance was reached first, and on the AST generic definition existing at all.

`tirGenericImplVtables` now builds it once the unit's maps exist. For each instance symbol and each interface it finds the TIR `impl` of that instance (`TPackage.impls` of the instances unit: target the instance, interface the interface instance, so a generic interface is paired only with the impl that implements that instance), picks the member for each interface method from the impl's `members` by the name the member's instance key spells, and lowers its TIR body with `instantiateTirBody` under the name the AST specialisation gives (`instIrName(<Pkg>.<Record>.<Iface>.<method>.<arity>, args)`), so an AST call of the same instance reuses the function whichever comes first. The vtable global is emitted by `emitGenericImplVtable`, the tail `genericImplVtable` also uses. An impl whose members the TIR does not hold (an interface method with no member, a member that does not lower) keeps the AST specialisation, after a trace line `takes the AST specialisation of its impl`; `genericImplVtable` and its AST upcast caller stay with the AST path.

## Consequences

Vtable slots no longer depend on the AST generic definition when the TIR holds the impl. The by-value box layout of an implementing instance (#8010) is applied after the vtables, as before.

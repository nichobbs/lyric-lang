# D908: native vtables carry a slot per instantiation of an interface method with type parameters

Status: accepted (docs/70 phase 4a, part 13; N0007, #7791).

## Decision

An interface method with type parameters of its own (`func map[U](self: in Self, d: in U): U`) dispatches on native through one extra vtable slot for each closed type argument list the program calls it at, inferred or explicit.

- **The slots come from `Tir.Mono`'s table** (`MonoResult.implMethodInsts`, D901, explicit arguments D903), passed to the code generator on the instances unit (`TirUnitInput.implMethodInsts`). Per non-generic interface, `collectGenericIfaceSlots` lists the distinct `<method>|<rendered arguments>` keys (`LlvmTir.tirGenericSlotKey`); they follow the method slots in `NIfaceInfo.genericSlots`, so the vtable struct, the box type and `TirIfaceLayout` already have them.
- **A call** (`lowerIfaceCall`) looks the slot up by method and rendered type arguments, takes the parameter and result types from the call (the verifier has checked them against the instantiated signature), and goes through the same GEP, bitcast and call sequence as a plain slot.
- **A vtable** of a heap implementor of such an interface is written by `finishGenericVtables` after every function is lowered: each generic slot is the row's impl member lowered from its TIR (`lowerWithTuples`) under `<record>.<Iface>.<method>__g<n>`, and its function type comes from the lowered function. Slots with no row (an implementor the call cannot reach) are null.
- **Refused with a precise N0007:** a by-value or protected implementer of an interface that has such slots (a thunk per extra slot, as `byValueVtableInitStr` has for the plain ones, is the follow-up), and generic interface instances with generic methods. The AST path still has no lowering for these methods; every caller goes through TIR.

## Validation

`scripts/ci/native-via-tir/ifacegenericmethods.l` (two heap implementors, inferred and explicit type arguments, a reference-typed argument, a plain method on the same interface) runs in `native-via-tir-e2e.sh` with every function lowered from TIR and again under AddressSanitizer.

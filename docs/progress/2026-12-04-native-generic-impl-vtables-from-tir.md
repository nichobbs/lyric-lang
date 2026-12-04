# Native: generic impl vtables name TIR instances; module values come only from TIR (D1108, D1109)

Docs/70 phase 4a, steps 2c and 3 of deleting the AST path. `tirGenericImplVtables` builds the vtable of a generic record or union instance from the TIR impl's member instances (`instantiateTirBody` under the AST specialisation's name) instead of `ensureFnInst`; `resolveTirGlobal` drops the AST literal fallback and `foldedNegativeLiteral` and `plainStringLiteral` are deleted.

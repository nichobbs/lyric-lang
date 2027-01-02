# The unread method-arity table is deleted (#8613)

Part of docs/70 phase 3. `SymbolTable.methodCallArities` and the MSIL copy of `calleeSites`, neither of which any backend read, are deleted (D1730).

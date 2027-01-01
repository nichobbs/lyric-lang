# Async and effect call sites are keyed by node (#8613)

Part of docs/70 phase 3. `SymbolTable.asyncCallSites` and `effectCallSites` are keyed by `NodeId` (D1723), and the by-reference call rewrite keeps the ids of the calls it rebuilds.

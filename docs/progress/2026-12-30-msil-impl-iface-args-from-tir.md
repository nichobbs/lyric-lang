# MSIL `impl` interface type arguments come from the typed IR (#8894, D1667)

- Dotnet types an `impl` block's interface arguments from `TImplDecl.ifaceArgs`; blocks without members are now recorded in the typed IR.

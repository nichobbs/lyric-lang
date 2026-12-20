# The MSIL code generator drops the registries nothing reads (D1529)

Step 7, first slice, of the MSIL AST deletion (docs/70 §13, phase 4c). 29 `CodegenCtx` fields that only the deleted AST lowering read (field-by-name tokens, constructor and function default expressions, function-typed field and parameter types, delegate masks, enum case ordinals and declarers, and the rest listed in D1529) are deleted with every write to them in `addPackageTokens` and its restored-package and stdlib registrars, and the helpers only those writes called. `codegen.l` goes from 29,035 to 27,720 lines.

`generic_carry.l` is not deleted: the native and JVM bridges, the MSIL bridge's imported-generic collection and contract-metadata emission still call it (D1529 lists them). D1529 also records what in the MSIL backend still reads the AST: the declaration headers `addPackageTokens` turns into Pass 1 rows and tokens.

Open: building the remaining registries from the typed IR (D1304 stage 3), and `generic_carry.l` once the other backends and the contract metadata no longer carry AST generics.

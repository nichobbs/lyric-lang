# MSIL signature, protected and value headers from the typed IR (#8894)

Second part of docs/70 phase 4 for the MSIL declaration headers (D1640). For
the packages a build compiles, function, method, `impl`, interface and
`extern func` signatures, protected fields and members, module values and wire
bindings are now typed from the typed IR's declarations instead of re-resolved
from the AST.

Output was compared against `main` over the standard library and about thirty
ecosystem projects, decoding every type, field, method signature, local,
instruction and type reference. They are identical except the full standard
library, where two `TypeRef` rows (`HttpResponseMessage`, `JsonDocument`) come
earlier: the token pre-scan now types them correctly and so interns them first.
Repeated builds give the same bytes.

Still typed from the AST: restored and standard-library dependencies, `impl`
interface arguments and external-interface validation, and declarations the
lowering adds, so `cctx.aliasTargets` and `resolveTypeAliasesMsil` remain.

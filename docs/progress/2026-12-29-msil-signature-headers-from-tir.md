# MSIL signature, protected and value headers from the typed IR (#8894)

Second part of docs/70 phase 4 for the MSIL declaration headers (D1640). For
the packages a build compiles, function, method, `impl`, interface and
`extern func` signatures, protected fields and members, module values and wire
bindings are now typed from the typed IR's declarations instead of re-resolved
from the AST.

Output was compared before and after over the standard library and about thirty
ecosystem projects. Projects are byte-identical; the full standard library is
identical in every type, field, signature, local and instruction, and differs
only in the order of `TypeRef` rows (host types the token pre-scan now types
correctly, which are interned earlier).

Still typed from the AST: restored and standard-library dependencies, `impl`
interface arguments and external-interface validation, and declarations the
lowering adds, so `cctx.aliasTargets` and `resolveTypeAliasesMsil` remain.

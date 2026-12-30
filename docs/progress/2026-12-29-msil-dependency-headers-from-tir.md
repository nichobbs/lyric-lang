# MSIL dependency headers from typed declarations (#8894)

Third part of docs/70 phase 4 for the MSIL declaration headers (D1641). The
cross-assembly references to standard-library and restored dependencies are now
typed from typed declarations: from the package interface where there is one,
and otherwise from the standard library's source, resolved in the symbol table
of the build's own check.

Output was compared against the previous commit by decoding every type, field,
method signature, local, instruction and reference in the standard library and
the ecosystem projects that build for dotnet. The differences are references
that were encoded as `Object` and now carry their declared types: the `key` and
`value` fields of `Std.Collections.MapEntry`, and the `Regex` parameter of three
`Std.RegexSafe` functions.

The new step adds about 60 ms to a hello-world build.

Still typed from the AST: the async pre-seed of signatures, `impl` interface
arguments and external-interface validation, and declarations the lowering adds,
so `cctx.aliasTargets` and `resolveTypeAliasesMsil` remain.

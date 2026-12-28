# D1592: the AST monomorphiser and its desugarer are deleted (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1591.

## Context

After D1591 nothing called `Lyric.Mono`'s specialisation engine, but `desugarCheckedFile` still shared its walker. Its rewrites (record `.copy`, argument order, function-value and hoist operand typing, list literal typing, tuple pattern bindings) change function bodies, which every backend now lowers from the typed IR. With the desugarer disabled, the JVM self-tests passed and the one dotnet failure was a `Byte` module value initialised from a literal: the backends register module values, constants and defaults from the file, so those declaration-level expressions still need the conversions the checker recorded.

## Decision

- `Lyric.Mono` is deleted, with its desugarer.
- `Lyric.Pipeline.pipeLowerDeclConversions` applies the recorded conversions (literal suffixes, `Float` literals, widening method calls) to module value and constant initialisers and to parameter and field defaults, and nothing else.
- The type and value argument substitution `Lyric.ImplDefaults` and the value-record copies use moves to `Lyric.TypeSubst`.
- Tests whose only subject was the engine (`mono_self_test.l`, `mono_result_audit_self_test.l`, the retention test in `derives_self_test.l` and the D888 copied-body test in `tir_build_self_test.l`) are removed with it. Specialisation behaviour is covered by the `tir_mono` self-test and the runtime generic self-tests, which pass unchanged.

## Not covered

The AST passes that still run for declaration headers (elaborator, `?` and `await` hoisting) and the checker site tables only the desugarer read are removed in the next slices of #8613.

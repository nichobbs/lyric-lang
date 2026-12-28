# D1634: the AST type rewrite is `Lyric.TypeRewrite` with typed options (docs/70 §4.4, #8894)

**Status:** accepted; implemented.

## Context

`Lyric.TypeAliasResolve` walked the whole AST to substitute aliases, and the middle end reused that walk for four other jobs (arrays as lists, array lengths, value-generic specialisation and erasure) by putting reserved keys into the alias map. The alias pass is to be deleted once the backends take their headers from `TTypeDecl` (#8894 slices 3-5); those jobs outlive it.

## Decision

- The walk is `Lyric.TypeRewrite`. A `TypeRewrite` record names what to rewrite (aliases, arrays-as-lists, array lengths, value-generic records) in typed fields; the reserved map keys are gone.
- `Lyric.TypeAliasResolve` only builds an alias rewrite, and is deleted with the last bridge that needs it.
- The project-wide alias table the pipeline uses for dot-named functions is `Lyric.Resolve.aliasTargetsInProject`.

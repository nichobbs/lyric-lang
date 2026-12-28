# The AST monomorphiser is deleted (docs/70 phase 3c, #8613)

`Lyric.Mono` and the checked-desugar walker it shared are gone (D1592). Function bodies come from the typed IR; the conversions the checker records on module values, constants and defaults are applied by `pipeLowerDeclConversions`, and the type substitution that remains lives in `Lyric.TypeSubst`.

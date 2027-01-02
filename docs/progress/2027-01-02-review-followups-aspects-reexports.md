# Review follow-ups: aspect config prefix, re-export notes, unknown stdlib import (#10728)

- A `config` block named `__aspect_...` is now T0284, because the weaver reads such a block's fields from
  `LYRIC_ASPECT_*` variables.
- The aspect block name, the reserved-prefix predicate and the woven-item annotation name live in `Lyric.Parser`.
- The reject corpus covers an `import` of a standard library package that does not exist (T0279).

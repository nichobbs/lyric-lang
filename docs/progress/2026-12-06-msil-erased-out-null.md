# MSIL: an erased `out` that the host leaves null keeps the caller's value (#9789)

A generic `@externTarget` stub over an erased host type (`ConcurrentDictionary<K, V>` as `object`) passes the host an
`object` temporary for each `out` slot and unboxes it back into the caller's slot after the call. For a missing key the
host writes `default(object)`, null, and the `unbox.any` into an `Int` slot threw `NullReferenceException` on both the
typed-IR path and the AST path (they share `emitGenericExternMember`). The write-back of a value-type slot now skips a null
temporary, so the caller's `out` argument keeps the value it had (a `TryGetValue` that misses returns `false`, as before).

`scripts/ci/msil-via-tir/externgeneric.l` gained the missing-key case over `ConcurrentDictionary<String, Int>`
(`msil-via-tir-e2e.sh`). The MSIL bridge also drops its copy of `releaseElides` for `Lyric.ContractElaborator`'s (docs/70
phase 4c part 10).

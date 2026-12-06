# Interface format 10 and the dependency-items census (docs/70 phase 5b, D1171)

Format 10 adds per-declaration attributes (`IfAttrs`: source position, `ref`/`foreign`, derives, `@sendable`, `@io`, in-body methods, `@externTarget` data, extern type names, `extern func` symbols). Readers accept 8, 9 and 10; an older artifact's attributes read as not carried.

`Lyric.IfaceItems` builds a package's declaration items from its interface, and `lyric interface census` compares them with the contract metadata's items per package (see D1171). The checker still reads the contract metadata path; switching a package over waits for its census to be empty.

# D1171: interface format 10 records the attributes a consumer's checker reads, and `Lyric.IfaceItems` builds a dependency's declaration items from an interface (docs/70 phase 5b, slice 2)

**Status:** accepted; implemented (format and shadow stage). Extends D1170 and D1180; the audit is on #8613.

## Context

The checker reads a dependency as `ImportedPackage.items`, the parse of the contract metadata's `repr` text. Docs/70 phase 5b moves that to the package interface. The interface of format 9 records signatures, types, contracts and defaults, but not what the checker also reads: whether a record is `ref` or `foreign`, a type's derives and `@sendable`, `@io`, an `@externTarget` function's target and hint, an extern type's declared name and spelling, an `extern func`'s symbol, whether a method is declared in its type's body, and the source order of declarations (the canonical image sorts by path, so a union's cases lost their order, and with it their tags).

## Decision

1. **Format 10** adds an `IfAttrs` block to every declaration (`position`, flags, `derives`, `externTarget`, `externHint`, `declName`, `symbol`). `carried` is false for a declaration read from format 8 or 9: a reader never takes a missing attribute for an absent one. The reader accepts 8, 9 and 10; the writer writes 10. 6b's fields (level, proof status, contracts) are unchanged and need nothing from this bump.
2. **`Lyric.IfaceItems`** (`lyric-compiler/lyric/iface_items/`) builds signature-only declaration items from an `Iface`, and `itemShapes` renders any package's items in one normal form (package qualifiers dropped, defaults reduced to their presence). Type expressions are rebuilt from `Ty` by declaration name; an extern type is named by `IfAttrs.declName`, gathered across the loaded packages (`externNamesOf`).
3. **`lyric interface census [--verbose] [--with <library>]... <dll|jar>`** is the shadow stage: for each package it compares the shapes of the contract metadata's items with those built from the interface and counts what differs. A default's thunk (`__lyric_default__...`, replaced by the typed default of D482), the `@pure` a `@pure` package applies to every function, and the public `val`s the contract leaves out are not differences.
4. The checker is switched to interface-built items per package only when that package's census is empty. Until then the contract metadata path stays, as the counted fallback for an artifact the seed built.

## Not yet in the interface

`impl` declarations, aspect, wire, config and scope content, extern package members and carried generic bodies (docs/70 §9.4) are the next slices.

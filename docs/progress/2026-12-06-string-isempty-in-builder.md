# String isEmpty builds as length == 0 (docs/70 phase 3c, D1156)

`s.isEmpty` on a `String` builds from the `String.length` built-in and an equality with `0`, with no new built-in or backend lowering, closing #9780.

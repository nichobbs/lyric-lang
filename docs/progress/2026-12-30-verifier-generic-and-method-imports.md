# Verifier: imported generic records and interface methods (#10383)

`lyric prove` now models an imported generic record, in signatures and at construction, and applies the
contracts of methods of a record known only by its package interface (D1664). Docs: language reference
"Calls in proofs".

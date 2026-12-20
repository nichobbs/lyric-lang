# 2026-12-06: package interface format 9 records contracts and proof status (docs/70 phase 6b, D1180)

Shipped: `Lyric.Iface` format 9. Each function declaration in a package interface carries its verification level, its proof status (`IfPNone`, `IfPProven`, `IfPAxiom`) and its contract clauses as typed TIR (`requires:` and `ensures:`, with source text, the declarations they name and a `complete` flag). Readers accept format 8 (the released seed's output) and read it as runtime-checked with no contract. Local ids are written as slots, so the interface hash is independent of unrelated functions.

Tested by `iface_self_test.l` (codec round trip, byte stability under builder numbering, an unbound local failing the write, versions 8 and 10) and `iface_build_self_test.l` (clauses, quantifiers, methods, axioms, incomplete contracts, version 8, hash stability).

Not yet: the verifier does not read these clauses and `lyric prove` does not write `IfPProven`; V0001/V0002 are not yet decided per function (slices 2 and 3 of phase 6b).

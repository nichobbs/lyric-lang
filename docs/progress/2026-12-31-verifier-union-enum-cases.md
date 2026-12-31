# Verifier: union and enum cases, imported callees over them (#10583, D1692)

`lyric prove` models enum and union cases as datatype constructors, applies the contracts of
imported functions whose signatures or clauses name another package's unions and enums (from
source or from a package interface), and picks a source-read imported overload by argument count.
Tests: `verifier_iface_self_test.l`. Limits are listed in D1692.

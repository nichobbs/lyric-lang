# Verifier: `match` over union and enum cases, package-qualified cases (#10592)

`lyric prove` translates case patterns over the datatypes of #10583 to their testers and
selectors, counts a `match` with an irrefutable arm per case as exhaustive, and reads
`Lib.Colour.Red` (or through an import alias) as the case. Cases of generic unions and of unions
with record or floating-point payloads are still not modelled.

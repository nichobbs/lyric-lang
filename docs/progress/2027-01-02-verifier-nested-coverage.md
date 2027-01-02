# The verifier counts nested case patterns towards exhaustiveness (#10736)

Arms that split a case between nested payload patterns (`Holds(Has(v))` and
`Holds(Nothing)`) were reported as not exhaustive (V0029) and the match value
was unknown. Coverage is now checked column by column over the payloads, for
user unions, enums, `Option` and `Result`.

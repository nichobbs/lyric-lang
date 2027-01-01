# Verifier: `Double` and value-record union payloads (#10592)

`lyric prove` models a union whose payloads include `Double` or a value record, so its cases can be
constructed, matched and read in proofs. Datatypes are declared in dependency order, which fixes a
malformed solver query for a record declared before one of its field's type. The verifier version is now
`lyric-verifier/2`. Generic unions remain (D1712).

# Caller-side checks for clauses with a `match` or a block (#10393)

A clause that reads a member of the record or interface by its bare name stayed callee-checked whenever it held any
`match` or block. It now does so only when a lambda, quantifier, `match` arm or block in the clause binds one of the
member names, so the other clauses are checked at the caller and name the caller's line.

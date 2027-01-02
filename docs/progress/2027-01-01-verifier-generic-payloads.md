# Proofs model union payloads over generic instantiations

A union payload may be `Option`, `Result`, an instantiation of a generic union or value record, or the union itself at
its own parameters (D1727). Imported generic unions are modelled, and an imported contract that binds names in a
`match` is applied rather than dropped (#10592). `Float`, sequence and mutable-record payloads stay unmodelled.

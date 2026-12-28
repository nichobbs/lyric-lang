# 2026-12-28: proofs apply imported Unit functions (#10383, D1609)

Calls of imported functions with a `Unit` result carry their contracts. Tests in
`verifier_iface_self_test.l`, including an `out` parameter whose postcondition the caller assumes; docs/01
updated.

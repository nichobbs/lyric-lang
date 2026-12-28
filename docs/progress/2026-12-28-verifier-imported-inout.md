# 2026-12-28: proofs apply imported inout and out contracts (#10383, D1608)

Calls of imported and sibling-file functions with `inout` or `out` parameters carry their precondition goals.
Tests in `verifier_iface_self_test.l`; docs/01 updated.

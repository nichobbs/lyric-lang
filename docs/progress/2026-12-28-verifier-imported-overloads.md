# 2026-12-28: proofs apply imported overloads (#10383, D1606)

`lyric prove` applies the contract of an imported overload when the argument count picks it; calls it
cannot resolve still report V0033. Tests in `verifier_iface_self_test.l`; docs/01 updated.

# 2026-12-07: a function used as a value is judged like a call of it (D1179)

docs/70 phase 6b follow-ups, slice B.

- The typed-IR call check records a reference to a function of another package as a use as a value; the same level rule applies and the message says "through a function value".
- Tests in `verifier_iface_self_test.l` and section 7 of `prove-imported-interface.sh`.

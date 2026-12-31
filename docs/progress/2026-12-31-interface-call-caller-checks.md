# Caller-side checks for interface calls (#10393)

A call through another package's interface now checks the interface's `requires:` at the caller, so the failure
names the caller's line (D1666).

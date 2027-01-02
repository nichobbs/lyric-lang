# D1723: the async and effect call-site tables are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1708 and D1709.

## Context

`asyncCallSites` (read by the typed-IR builder and by the mode check's F0045 and F0046) and `effectCallSites` (Y0003, Y0008) were keyed by the call's span. The mode check reads `asyncCallSites` from the file after the middle end's rewrites, not from the file the checker saw.

## Decision

Both tables are keyed by the call's `NodeId`, and a call with id 0 is never recorded. A pass between the check and a reader keeps a call's id when it rebuilds the call. The rewrite that turns a by-reference dot call into a plain call now does, although no such call is `async` today (an `async func` takes no `out` or `inout` parameter, T0183).

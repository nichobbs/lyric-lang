# D1671 - An unreadable host hierarchy warns (T0271, #8787)

**Status:** shipped.  Amends D352 item 2.

## Context

D352 types `T.new(args)` and decides extern assignability from the host's
hierarchy.  Where the bridge could not locate the actual type it accepted the
assignment and said nothing, so a missing jar or reference assembly turned the
check off silently.

## Decision

The assignment is still accepted, and the checker reports the warning T0271
once per host type, at the `extern type` when the checked file declares it and
at the file's `package` line otherwise.  It is not an error: the backends
resolve the value where it is bound, and a build that cannot read a type it
never needs to would otherwise fail.

With this, #8787's plan is complete: host-hierarchy assignability and typed
`.new` results (D352), with `java.lang.String` / `System.String` construction
typed as Lyric's `String`.

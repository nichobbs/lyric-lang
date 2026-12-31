# D1678: functions are keyed by name and parameter count (#10497, docs/70 §4.2)

**Status:** accepted; implemented. Supersedes D313 item 3's "parameter types as written" discriminator and narrows D1637.

## Context

A function's `DefPath` carried its parameter types as spelled, so the spelling had to mean the same outside the declaring file (D1637 rewrote import heads first) and a package interface's consumer parsed types back out of the key. #10497 proposed deriving the discriminator from the checker's types instead.

## Decision

1. No type is needed. Two functions or methods of one name in one declaration space differ in how many parameters they take (T0001, T0162), so the discriminator is one placeholder per parameter: `P::norm(_,_)`. The `(...)` shape is kept, so code that finds a key's name by cutting at `(` is unchanged.
2. `impl` keys still spell their interface and target, which D1637's step (now limited to those and `where` bounds) keeps package-qualified.
3. A record or protected type member's parameter written with `Self` was recorded only in the key's spelling. It is now `IfAttrs.paramSpellings`, beside `retSpelling`.
4. The interface format is 18.  A reader rewrites the keys of an older file to this spelling as it reads it, taking `paramSpellings` from the old key, so an existing library stays usable and the oldest readable format is unchanged.  The upgrade is exact: the only thing format 18 adds to a declaration is `paramSpellings`, which the old reader took from the same key text, so nothing is defaulted or guessed. So the minimum stays 16 (the format of the 0.7.18 and 0.7.19 releases), which also keeps a build linking libraries the previous release built. `testdata/iface` holds a format 16 and a format 17 interface that `iface_self_test.l` reads.

## Consequences

Keys no longer change when a parameter type is renamed or respelled. `respelledParams` and `stripParamQualifiers` are deleted.

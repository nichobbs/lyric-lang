# D1603: T0213 rejects a private declaration the interface cannot export; contract helpers are hidden exports (docs/70 §9.3, §10.1)

Status: accepted; implemented.

## Context

§9.3 lists T0213 (a carried body, default or contract references a declaration that is neither `pub` nor a hidden export) but the producer did not check it. Adding the check found that the hidden-export closure only followed the contracts of generic functions, so a `pub` non-generic function's `requires:` naming a private helper (as in `Std.HttpEngine`) exported no helper.

## Decision

1. The closure follows the contract of every declaration the interface holds, so the helpers any exported contract names are hidden exports (§10.1).
2. After the closure, a private declaration still named by a carried body, contract or default and not declared is `T0213` at the library build. Today that is a private interface or extern type; records, unions, enums, distinct and opaque types, functions and `val`s are exported (D1602, D1176).

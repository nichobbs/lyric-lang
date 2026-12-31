# D1670 - Type-parameter substitution is by binder only (docs/70 phase 3a, #8780)

**Status:** shipped.  Completes D337 item 4.

## Context

D337 gave every `TyParam` the declaration that binds it and added
`substituteTyParamsOwned`, but the checker's callers still used the name-only
`substituteTyParams`.  Where a method bound its own parameter under the same
name as its owner's (`record Box[T] { func pass[T](x: in T): T }`), the
receiver's argument replaced the method's `T` as well, and a correct call was
rejected.

## Decision

1. `substituteTyParams` is deleted.  Every caller passes the binder of each name:
   `ResolvedSignature.genericOwners` for a signature, the owner's key for a
   member of a generic type, the declaration's name for a record, union, opaque,
   protected, distinct or interface declaration, and `CallParent.genericOwners`
   (new) for the expected type of a nested call.
2. `substituteTyParamsOwned` no longer falls back to matching by name when
   `owners` is shorter than `names`: a name with no owner is not substituted.
   Every `TyParam` has a binder (D343), so a missing owner is a caller bug.

## Consequences

The change can only keep more types distinct (docs/70 §12.2).  Census: the
compiler, stdlib and ecosystem libraries.

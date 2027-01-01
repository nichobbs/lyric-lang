# D1708: the checker numbers its own input (docs/70 phase 3b, #8613)

**Status:** accepted; implemented. First step of the `NodeId` re-key of the checker's span-keyed tables (D370's end state).

## Context

The checker records what the typed-IR builder reads under each node's `NodeId`, and records nothing for a node with id 0. Only the build pipeline and the native code generator call `renumberNodeIds` before checking. A check from the language server, the verifier or a direct caller saw every id as 0, so those records were empty there. A table moved from a span key to a `NodeId` key would be empty on those paths too, and some of those tables drive diagnostics.

## Decision

`checkWithImportedPackagesCore` numbers its input when no node has an id, after desugaring module-level `val` patterns, and returns that file as `CheckResult.file`. An already numbered file keeps its ids: the caller looks records up through them, and the desugaring rebuilds part of the tree, so a second numbering would shift them. In that case the desugared nodes stay 0, as before.

Ids belong to one numbering of one file. A consumer must look a record up through the file that was checked, or a copy numbered the same way, never through a rewritten copy (its rebuilt nodes are 0).

## Consequences

- Every check path records the same per-node data as a build.
- A check walks its input once to see whether it is numbered.
- Span-keyed tables are unchanged; they move in later steps (#8613).

# The checker numbers its own input (#8613)

First step of the `NodeId` re-key of the checker's span-keyed tables (D1708).
The type checker now gives every node of its input an id, so the records it
keeps under `NodeId` exist for the language server, the verifier and direct
checks as they do for a build.

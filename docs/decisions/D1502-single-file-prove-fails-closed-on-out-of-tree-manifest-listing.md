# D1502 - A single-file proof of a file listed from outside its tree has an unknown package scope (#8188)

**Status:** shipped. Completes D174 (#8178).

## Decision

1. **Fail closed.** `lyric prove <file>` reads only the file's ancestor
   manifests (D174). A manifest elsewhere that lists the file builds a package
   the proof cannot see, and a sibling in it may declare its own `Result` or
   `Option`. When the file belongs to a workspace and a member's manifest lists
   it from outside that member's directory tree, the scope is unknown (the same
   state as a broken ancestor manifest), so the proof is never relative to a
   guessed package: an obligation that depends on the package's types is
   `V0033`.
2. **The warning names what to do.** `Lyric.Discovery.outOfTreeListing` returns
   the manifest and the package entry; the proof prints them and points at
   `lyric prove --manifest <that manifest>`, which proves the package with the
   files its build merges (and warns about the out-of-tree entry).
3. **Not done here.** A manifest that is not reachable through a workspace root
   above the file stays invisible to a single-file proof, as D174 documents. A
   reverse index of out-of-tree entries would need a workspace-wide scan on every
   proof and was not chosen. Symbolic links and NFC/NFD spellings (the second
   half of #8188) need a canonical-path call in `Std.Path` on every target and
   are a separate change.

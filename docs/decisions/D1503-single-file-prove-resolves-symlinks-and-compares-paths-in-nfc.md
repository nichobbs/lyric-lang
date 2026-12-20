# D1503: single-file `lyric prove` resolves symbolic links and compares paths in Unicode NFC

Status: accepted. Closes #8188 together with D1502.

## Context

D174 bounds a single-file `lyric prove <file>` to the manifests above the
file. `Lyric.Discovery.pathKey` compared paths lexically, so a file reached
through a symbolic link, or spelt in a different Unicode normalization form
than its manifest entry, did not match its entry and the directory scan
applied instead. The scan can leave out a sibling the manifest merges in,
which makes a proof hold for a smaller package than the one built.

#8188's plan was a new `Std.Path` canonicalise call with a kernel per target.
`Std.File.realPath` (resolves every link, no `.` or `..` left, `Err` for a
path that names nothing) already exists on dotnet, the JVM and native, and
`Std.String.normalize` is NFC on all three, so no new kernel is needed.

## Decision

`Lyric.Discovery.pathKey(p)` is the lower-cased NFC form of `canonicalPath(p)`:
`normalizePath(File.realPath(normalizePath(p)))`, or `normalizePath(p)` when
the path does not resolve (a missing file, a dangling link, an unreadable
directory).

- Links: resolved. A manifest entry and a file that name one file through
  different links get one key.
- Unicode form: NFC. macOS stores names decomposed and Linux and Windows keep
  the bytes written, so no platform spelling is canonical; NFC is the one form
  both sides can be brought to. `realPath` returns the on-disk spelling, so
  both sides are normalized after it.
- Case: still folded, as before. It adds files to a package on a
  case-sensitive filesystem, which is conservative; where a match removes
  files (`otherEntriesWithin`) the exact `normalizePath` stays in use.
- Manifest search: `containingEntries` walks the ancestors of the file as
  spelt and, when it differs, of the file's real location, each manifest read
  once. A file reached through a link is built from the target's tree.
- A path that does not resolve falls back to the lexical key, so behaviour
  for a nonexistent file is unchanged.

## Consequences

No stdlib API or kernel changes. `scripts/ci/prove-package-scope.sh` covers a
symlinked file and a symlinked directory; `cli_shared_self_test.l` covers the
key.

# D1728: a native executable build without `main` is N0038 (#10695)

**Status:** accepted; implemented.

## Decision

A `--target native` build that produces an executable (no `--shape`, not a library build for `lyric publish` or the
standard library) and whose entry package declares no `func main()` with no parameters reports N0038 before linking.
It used to fail in clang with an undefined reference to `main` under N0004.

A library is not built as one implicitly: publishing one is `lyric publish` (docs/76), which has its own archive and
interface layout.

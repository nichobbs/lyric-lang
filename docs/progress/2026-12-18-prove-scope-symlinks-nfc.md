# Single-file prove scope: symlinks and NFC (D1503, #8188)

`Lyric.Discovery.pathKey` now resolves symbolic links (`Std.File.realPath`) and
compares in Unicode NFC, and `containingEntries` also walks the manifests above
the file's real location, so a single-file `lyric prove` of a file reached
through a link or an NFD spelling finds its package's manifest. No new stdlib
API: `File.realPath` and `String.normalize` already exist on all three targets.
`scripts/ci/prove-package-scope.sh` gained symlinked-file and
symlinked-directory cases; `cli_shared_self_test.l` covers the NFC key.

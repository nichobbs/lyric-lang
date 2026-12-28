# D1582: lyric.lock records a native library's satellites (docs/76 §8.2)

**Status:** accepted; implemented. Refines D1564 and docs/76 §8.2.

A registry entry of `lyric.lock` for a package that carries a satellite index gets one line per published satellite:

    satellite = "<triple> <content_sha512>"

copied from the index, for every triple, so the lock does not depend on the machine or the `--target` that wrote it.
A lock holding any such line is `[workspace] version = 2`; other locks keep `version = 1`, so restoring a project with
no native library changes nothing. `--locked` fails when the lines differ, and each downloaded satellite is checked
against its hash.

`lyric restore` downloads the satellites a build needs with a second `dotnet restore` of `PackageDownload` items (the
same sources and credentials as the dependencies), for the host triple and `[native].triple`, when `--target` is
`native` or absent. Checking that every listed satellite exists, not only the needed ones, waits for N-P4, when more
than one triple is published. Diagnostics: `B0073` (unreadable index), `B0074` (needed satellite missing), `B0075`
(content mismatch).

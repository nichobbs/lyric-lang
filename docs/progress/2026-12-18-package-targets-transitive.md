# Transitive and pre-download `[package] targets` checks (#9031, D1513)

`lyric build`, `test` and `run` now refuse a dependency that excludes the
target at any depth: path, workspace, git and registry dependencies share one
walker, and a registry package's own Lyric dependencies are read from the
`<dependency>` elements of its `.nuspec`. `lyric restore --target` reads the
`.nuspec` files from nuget.org before it downloads, and stops with F0055 first.
`lyric search --target` reports when it filtered only the first 100 matches,
and a search entry's tags are read from that entry alone.

Not part of this change: git dependencies are restored but not linked (#9037).

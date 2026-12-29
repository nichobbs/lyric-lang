# `features` and `define` on a dependency entry (D1655)

A `[dependencies]` entry can name the features and build defines the dependency must have. One manifest means the same
thing on every target:

- Source dependencies (path, workspace, git) are built with the requested features; `define` on one is `B0082`.
- On `--target native`, a published dependency is linked from the variant built with exactly the resulting features and
  defines (`B0077` if none). Of identical variants the first by name is taken.
- On `--target dotnet`, the published build's package interface (format 17, which records features and defines) is
  checked: `B0081` when something is missing. Format 16 interfaces are still read; asking anything of one is `B0081`.
  `--target jvm` has no published build to check, so a request on a registry dependency is `B0081` there.
- Requests from the root, source dependencies and the manifests published libraries ship (`lyric-manifest/lyric.toml`,
  or `lyric-native/lyric.toml` in a native library) are unioned; conflicting defines are `B0079`, unknown features
  `B0080`.

Surface and linkage hashes are written at format 16 so that moving to format 17 does not make unchanged dependencies
look changed.

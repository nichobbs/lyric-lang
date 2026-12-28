# A native build links restored satellites (docs/76 N-P3)

`lyric build --target native` of an executable now links the published
satellite of each registry dependency that carries one: the `debug` variant, or
`release` with `--release`. It checks the satellite against `lyric.lock` first,
and collects the C libraries the library's `lyric.toml` declares. `lyric
restore` follows the libraries a library depends on and takes `--triple`.
`B0076` (two versions) and `B0077` (no matching variant) are new.
`scripts/ci/native-satellite-publish-e2e.sh` builds and runs a consumer of the
library it publishes, in both variants.

Not yet: `lyric test` against a published library, publishing a native library
that depends on one, named variants, and dependency-requested features.

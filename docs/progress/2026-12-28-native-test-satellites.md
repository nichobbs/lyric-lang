# lyric test links published native libraries (docs/76 N-P3)

`lyric test --manifest <lyric.toml> --target native` now links the `debug`
variant of each published library the project depends on, as `lyric build`
does. `scripts/ci/native-satellite-publish-e2e.sh` runs a test against the
library it publishes. Publishing a library that depends on a published one is
still not supported.

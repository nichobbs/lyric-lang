# `lyric publish` packs a native library's satellite (docs/76 N-P3, D1581)

Behind `LYRIC_NATIVE_SATELLITES=1` (off until restore can fetch satellites), publishing a library that supports
native builds its archive sets for the host triple in the `debug` and `release` variants, packs them as
`<id>.lyric-native.<triple>`, adds `lyric-native/satellites.toml` to the main package and pushes the satellite first.
`lyric search` leaves satellites out. A package id containing `.lyric-native.`, or a native library id over 61
characters, is `B0071` (always, not only under the switch); an oversized satellite is `B0072`. Restore, lock records
and consuming a restored library are still to come.

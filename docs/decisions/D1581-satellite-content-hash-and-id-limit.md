# D1581: the byte form of a satellite's content hash, and the library id limit (docs/76 §8.1)

**Status:** accepted; implemented (packing). Refines D1564 and docs/76 §8.1.

## Content hash

`content_sha512` is the lowercase hex SHA-512 of the UTF-8 text made of one line per file of the satellite's
`lyric-native/` tree:

    <lowercase hex SHA-512 of the file's bytes>  <path>\n

(two spaces), the lines in ordinal order of `<path>`. `<path>` is relative to the package root, begins with
`lyric-native/` and uses `/`. Nothing else is included: no sizes, times, permissions or the `.nupkg`'s own metadata,
which differ between machines and which a feed may rewrite. The same files therefore give the same hash on every
platform; `lyric-compiler/lyric/satellites_self_test.l` pins a value computed by an independent implementation and
runs on every target, and `scripts/ci/native-satellite-publish-e2e.sh` recomputes a published satellite's hash.

## Library id limit

docs/76 put the longest satellite suffix at 38 characters and the limit at 62. `.lyric-native.` (14) and
`aarch64-unknown-linux-gnu` (25) are 39, so a 62-character id would give a 101-character package id. The limit is 61.

## Diagnostics

`B0071`: a package id that contains `.lyric-native.`, or a native library id over 61 characters. `B0072`: a satellite
over the 250 MB package limit.

## Index

`lyric-native/satellites.toml` in the main package: `format = 1`, then per satellite `triple` and `content_sha512`,
and per variant `name`, `profile`, `native_abi`, `rt_abi` and `llvm_major`. Variant settings beyond the implicit
`debug` and `release` (features, defines, contract modes) join the variant table with `[native.variants]`.

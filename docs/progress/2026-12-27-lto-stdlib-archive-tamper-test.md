# Tampered ThinLTO stdlib archive is tested (#10370)

`scripts/ci/native-stdlib-prebuilt-e2e.sh` now also builds a project with a path dependency under the internal switch
`LYRIC_NATIVE_PREBUILT=lto`, the only build that links `libLyric.Stdlib.lto.a`. It checks that a tampered LTO archive is
refused with `B0070` (by `lto_archive_sha256`), and that tampering with the plain archive instead does not stop an LTO
build. Test only, no compiler change.

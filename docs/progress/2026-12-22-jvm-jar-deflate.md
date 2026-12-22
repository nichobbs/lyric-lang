# JVM jar entries are DEFLATE-compressed

`Jvm.Zip.buildJar` stored every entry uncompressed. It now compresses each
entry with `Std.Zip.deflate` and keeps the stored form only when that is not
larger. A hello-world jar holding 83 KB of entries is now a 41 KB file.

`lyric-compiler/jvm/zip_self_test.l` checks that `Std.Zip` reads the entries
back unchanged. This is a step towards shipping `Lyric.Stdlib.Jvm.jar`
(docs/70, #8615).

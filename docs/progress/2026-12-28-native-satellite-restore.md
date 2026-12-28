# `lyric restore` records and verifies a native library's satellites (docs/76 N-P3, D1582)

Restoring a registry dependency that carries a satellite index writes each published satellite's content hash into
`lyric.lock` (format 2) and, for a native or targetless restore, downloads the satellite for the project's triples and
checks its content (`B0074`, `B0075`). `scripts/ci/native-satellite-publish-e2e.sh` publishes to a local folder feed,
restores for `dotnet` and `native`, and tampers with the downloaded files. A build does not yet link a restored
library; that is the next slice.

# lyric-search: the live tests build and run on native (#10631)

`tests/search_live_tests.l` defined its fake engine only for `dotnet` and `jvm`, so the file did not build
for `--target native`. The fake now runs on a thread started through `Std.HttpServerHost`, the shared
server driver's concurrency seam, which is one definition for all three targets. The native CI lane runs
the lyric-search suites for the Elasticsearch and Meilisearch backends.

# The lyric-web native benchmark has a checked-in manifest (#9358)

`scripts/ci/http-server-benchmark.sh web-native` builds `benchmarks/http_server/server_web.l` through
`benchmarks/http_server/web_native/lyric.toml` instead of generating a throwaway manifest. A native build compiles one
file alone (D123), so a program that uses `lyric-web` needs an application manifest.

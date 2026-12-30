# Satellites cross-published from Linux are consumed on macOS, Linux arm64 and Windows

`scripts/ci/native-satellite-cross-e2e.sh` publishes a native library on Linux x86-64 for four triples and, on each
consuming host, restores it from that feed and links and runs a program in the debug and release profiles. A
`cross-satellites` job in `native-platforms.yml` and `windows-build.yml` publishes; the macOS, Linux arm64 and Windows
jobs consume (docs/76 §12, N-P4).

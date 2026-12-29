# Publishing a native library that depends on published ones (docs/76 N-P3)

`lyric publish` now builds a library's archives against the satellites of the
published libraries it depends on. The build record hashes what the library
uses of them, so a consumer's drift check covers them.
`native-satellite-publish-e2e.sh` publishes such a library and runs a consumer
that links both.

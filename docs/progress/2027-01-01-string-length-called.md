# `s.length()` names the property; `tir-builder-shapes` fixture updated

Since #10605 a host `String` result is a Lyric `String`, so
`JString.valueOf(x).length()` is `T0044`. The message now says that
`String.length` is a property. The `jvm_host_chain_counted` fixture of
`tir-builder-shapes-e2e.sh` expected that chain to stay untyped, which failed
the `library-tyerr-census` job on `main` (the job runs only in the full suite, so
the pull request did not run it); the chain is now its own built-and-run case.

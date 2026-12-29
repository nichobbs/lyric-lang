# The native build record names versions

`<Pkg>.native.toml` records the library's version and, for each dependency it was compiled against, that dependency's
version (docs/76 §2). `B0068` names the recorded version and, when the build knows it, the one it has.

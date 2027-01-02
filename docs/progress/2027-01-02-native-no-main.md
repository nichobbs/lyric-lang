# Native library with no `main` (#10695, D1728)

`lyric build --target native` of a package with no `main` reports N0038 and what to do instead, not clang's
undefined-reference error.

# native: a qualified `impl` target is no longer captured by a local type (#10499)

`impl I for Other.Pkg.T` in a package that also declares a `T` attached the `impl` to the local type on
`--target native` and failed with N0007. The native backend now keeps the written path for another package's
type, both in the names of the `impl`'s methods and in the typed-IR member lookup.

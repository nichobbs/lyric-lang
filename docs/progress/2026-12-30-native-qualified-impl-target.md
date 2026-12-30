# native: a qualified `impl` target is no longer captured by a local type (#10499)

`impl I for Other.Pkg.T` in a package that also declares a `T` attached the `impl` to the local type on
`--target native` and failed with N0007. The native backend now keeps the written path for another package's
type, both in the names of the `impl`'s methods and in the typed-IR member lookup.

The JVM backend had a related capture: in a path-dependency build, a bare type name could resolve to another
package's private type of that name. An exported type now takes the name.

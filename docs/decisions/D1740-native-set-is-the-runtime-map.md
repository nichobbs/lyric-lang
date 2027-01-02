# D1740 — On native, `Set[T]` is the runtime map from `T` to an unread value (#10721)

**Status:** accepted

`--target native` lowers `Std.CollectionsHost`'s `Set[T]` (the `HashSet`1` host
type the checker already gives every target) as the lyric-rt `Map` from `T` to a
`Bool` that is never read. Hashing, the D172 equality relation, reference
counting, `==` and content hashing of records that hold a set are then the ones
`Map` already has, and no second container exists in the C runtime. The member
types a `Set` accepts are therefore the key types a `Map` accepts.

No `_kernel_native/` twin of `collections_host.l` is added: `List` and `Map`
are recognised by host type name in the native code generator, and `Set` follows.

`for x in s` walks a snapshot of the members taken when the loop starts. Dotnet
and the JVM forbid a change to the set during iteration, so no program that is
valid there observes the difference.

A `Map` or `Set` with `Float`/`Double` keys uses the custom hash and equality
functions (`lyric_map_new_scalar_custom`). The kernel otherwise compares a
scalar key by its bits, which split `0.0` from `-0.0` and NaN payloads from each
other, unlike dotnet and the JVM.

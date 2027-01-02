# `Set[T]` on `--target native` (#10721)

Native now has `Set[T]` and `Std.Set`: `newSet`, `add`, `contains`, `remove`,
`count`, `clear`, `for`, `==`, content hashing inside records, and
`toString` as `{a, b}` ordered by the rendered member (D1740). It is the lyric-rt
map with an unread value, so a member may be any type a `Map` key may be.

Also fixed: a native `Map` with `Double` or `Float` keys held `0.0` and `-0.0`,
and different NaN payloads, as different keys.

Verified under AddressSanitizer in `llvm_collections_self_test.l`, and the `Set`
case is back in `structural_tostring_native_self_test.l`.

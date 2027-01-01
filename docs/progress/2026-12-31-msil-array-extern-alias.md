# Array extern-type aliases in `@externTarget` signatures (#8815)

`extern type ByteArray = "System.Byte[]"` in an `@externTarget` parameter or
result is now encoded as `byte[]` instead of `object`, so the member binds
(it failed with `MissingMethodException`), and an array argument matches a
`System.Array` parameter (`Buffer.GetByte`, `Array.Reverse`).

An array-to-`System.Array` match is a last resort: an overload that takes the
array type itself (`Array.Reverse<T>(T[])`) is always preferred.

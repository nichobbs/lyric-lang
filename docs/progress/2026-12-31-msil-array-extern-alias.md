# Array extern-type aliases in `@externTarget` signatures (#8815)

`extern type ByteArray = "System.Byte[]"` in an `@externTarget` parameter or
result is now encoded as `byte[]` instead of `object`, so the member binds
(it failed with `MissingMethodException`), and an array argument matches a
`System.Array` parameter (`Buffer.GetByte`, `Array.Reverse`).

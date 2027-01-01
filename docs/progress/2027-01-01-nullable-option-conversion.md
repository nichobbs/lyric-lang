# `T?` is read as `Option[T]` (#10617, #10619, #10630)

A `T?` is converted to `Option[T]` wherever one is expected, or by `.toOption()`,
on dotnet, the JVM and native, which now lowers `T?` of a reference type and
`??` (D1711). Interface format 20.

- A printed value holding a `T?` shows it as `Some(v)` or `None` (#10619).
- On dotnet a `T?` is held as `object` by Lyric's own code; host member
  signatures name the inner type. A `T?` passed to a `T?` parameter or to a
  host member builds, as does `Int?`, held boxed.
- A boxed host scalar (a host `Object`, or a JVM wrapper) is read as `Int?`
  rather than failing with I0003 (#10630).
- Native refuses a nullable scalar with N0007 naming #10629.

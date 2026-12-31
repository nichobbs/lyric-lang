# A record method can take `Self` inside a type argument on .NET (#10547)

- A record's or protected type's own method with `Self` inside a type argument of a parameter or result (`Option[Self]`, `List[Self]`, `(Self) -> Int`) failed the dotnet build with `I0004`: the header typed the nested `Self` as `object` while the body typed it as the type itself.
- The header now reads it as the type itself (`substSelfTy`). An interface member's `Self` stays `object` at any depth.
- Covered by `impl_self_spelling_self_test.l` on dotnet and the JVM.

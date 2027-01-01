# Uses of a `T?` other than `??` are T0276, not internal errors (#10613, #10616)

A case pattern, `?`, a member or method, `==`/`!=`, `println`, `toString`,
concatenation and interpolation of a `T?` type-checked and then failed the
typed IR build or lowering with `I0001`, `I0002` or `I0004`. Each is now
`T0276` at its source position, naming `??` (D1694). `T?` stays a type of its
own (the owner's decision on #10617).

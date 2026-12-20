# MSIL via-TIR: `String.codeUnitAt` lowers from TIR; `Float.toChar` is pinned

docs/70 phase 4c, part 10, slice 5.

- `String.codeUnitAt` lowers from TIR as the AST lowering does it: `String.get_Chars(int32)`, an `int32` code unit with surrogates included (the `stringGetChars` token D1138 added). The census counted it as the builtin fallback of `StringCodePointsSelfTest`.
- `scripts/ci/msil-via-tir/tochar.l` also covers `Float.toChar` and `codeUnitAt` (a review suggestion of #9798); negative, above-0xFFFF and NaN receivers each fault the program and are left to a separate fixture.

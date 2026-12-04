# JVM TIR lowering: stringToUtf8Bytes and own-package opaque field reads (D1026, D1027)

`stringToUtf8Bytes` lowers from TIR as a boxed byte slice (D1027, `scripts/ci/jvm-via-tir/utf8.l`), and a field of an opaque type declared by the unit is read through its `$name` accessor instead of falling back (D1026, `scripts/ci/jvm-via-tir/ownopaque.l`; `Std.Http` goes from 41 to 52 of 74 functions lowered). Constructions, copies and field writes of an opaque type and the general host `byte[]` conversion remain on the AST path.

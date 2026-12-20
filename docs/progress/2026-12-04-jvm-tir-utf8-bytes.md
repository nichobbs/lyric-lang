# JVM TIR lowering: stringToUtf8Bytes (D1027)

`stringToUtf8Bytes` lowers from TIR as a boxed byte slice (D1027, `scripts/ci/jvm-via-tir/utf8.l`): the host `byte[]` becomes the `Object[]` of `java.lang.Byte` a `slice[Byte]` is. The general host `byte[]` conversion (D991 item 3) remains on the AST path. Own-package opaque types are D1113.

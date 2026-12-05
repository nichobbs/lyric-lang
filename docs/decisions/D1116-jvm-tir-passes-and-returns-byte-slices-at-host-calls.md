# D1116: the JVM TIR lowering passes a `slice[Byte]` to a host `byte[]` and boxes a `byte[]` result

Status: accepted (docs/70 phase 4b).

A `slice[Byte]` is an `Object[]` of `java.lang.Byte`s (D991, D1024). A host method that takes a `byte[]` (`OutputStream.write`, `ByteBuffer.wrap`, `ByteArrayInputStream.new`) gets a copy: the metadata lookup is made with the `byte[]` the slice stands for, a loop copies the elements into a new `byte[]` (so a host that writes into the array does not change the slice, which is what the AST lowering's marshalling does too), and every operand waits in a local while the loop runs because the loop's branch targets need an empty operand stack. A host method that returns a `byte[]` where the Lyric type is `slice[Byte]` has the result boxed element by element with `emitBoxBytes` (D1027). Other array types at a host boundary (`int[]`, `String[]`, a typed `array[N, T]` of a primitive) keep the fallback.

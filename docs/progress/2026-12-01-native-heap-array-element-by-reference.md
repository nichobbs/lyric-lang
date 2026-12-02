# Native: a String array element passed inout or out lowers from TIR (D913)

`f(strs[1])` where `f` takes `inout`/`out` and `strs` is `array[2, String]` no longer leaves the caller on the AST path: the element is copied into a temporary and written back through `lyric_list_set`. `llvm_heap_self_test.l` pins it under ASan (300 rounds, leak-free); `protected_byref_self_test.l` no longer reports the `array[2, String]` fallback in strict mode. Generic protected types (`Store[Int]`) remain on the AST path.

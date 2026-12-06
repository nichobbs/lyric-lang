# D1157 - A tuple or list literal of parameter-typed values copies arrays at an instance

**Status:** shipped

D1152 made `Tir.Mono` copy a value typed as a type parameter that an instance binds to an array where it is stored (an initialiser, an assignment, a field of a constructed record or `.copy` update, a `return`, a function's result). A tuple literal `(a, b)` and a list literal `[a, b]` of such values were not among those places, so `pair[T](a, b): (T, T)` at `T = array[2, Int]` shared its arguments' storage with the pair. The elements of a tuple and of a list literal are stored values too and take the same copy (#9760, of which this closes the tuple and list literal cases; an aggregate that holds an array read through a call, such as `Option[T]` built by a function other than a constructor, is the same shape D1152 already covers through the constructor's fields). Pinned by `tir_mono_self_test.l`.

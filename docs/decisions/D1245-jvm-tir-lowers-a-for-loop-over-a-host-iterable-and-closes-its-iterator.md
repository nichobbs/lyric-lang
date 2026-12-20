# D1245 - JVM TIR lowers a `for` over a host `java.lang.Iterable` and closes its iterator

**Status:** shipped

`for x in s` where `s` is an `extern type Iterable = "java.lang.Iterable"` (a user record implementing the JDK's own `Iterable`, docs/51) was a fallback ("a for loop over extern java.lang.Iterable", 8 functions in `for_loop_dispose_extern_jvm_self_test.l`). `iterableElemOf` knows a `java.lang.Iterable` with one type argument; a declaration naming no element type takes the type the loop's pattern binds (`iterableElemOfLoop`). The loop is `lowerForIterable`'s `Iterator` protocol, and for a host `Iterable` it opens the same region as a `for` over a generator (`beginIterFin`, D143): the iterator is closed when it is `AutoCloseable` on every way out of the loop (exhaustion, `break`, `return`, `?`, a jump to an outer loop, a panic), once, with the consumer's exception winning over one `close()` raises.

`for_loop_dispose_extern_jvm_self_test.l` goes from 4 of 12 to 12 of 12 functions lowered from TIR and passes with the lowering on.

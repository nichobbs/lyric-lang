# Native: an async interface method may take a bare Self (D914)

A call through an interface value of an `async` method that takes the receiver's own interface (`async func join(self: in Self, other: in Self): Int`) lowers from TIR on `--target native`, for heap and by-value implementers; before, the caller stayed on the AST path. An async method that returns `Self` is refused with a named N0007 instead of the earlier slot-read error. Tests in `llvm_self_test_async.l`.

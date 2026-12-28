# The library build rejects what its interface cannot export (docs/70 §9.3, D1603)

A private declaration that a carried body, default or contract names and that
the interface cannot export is now `T0213` in the library build, instead of a
failure in the consumer. The private helpers of a `pub` function's contract are
exported (they were followed for generic functions only).

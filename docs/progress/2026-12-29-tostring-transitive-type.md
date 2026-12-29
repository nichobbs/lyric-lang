# `toString` of a type that arrives through another package (#10473)

`toString` of a record, union or enum whose package the file does not import (an `IOError` from `Std.File` or
`Std.Process`) type-checked and then failed to build on every target (I0004, J0010, N0007): the synthesised renderer
named the type by its package path, which did not resolve without an import. The generated file now imports each such
package under a private alias. `structural_tostring_self_test.l` and its native twin cover it.

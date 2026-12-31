# A length parameter is rigid in its body (#10571, D1685)

`array[N, T]` is no longer a wildcard inside a value-generic function or record
method, so a wrong length is a compile error instead of a run-time panic or an
I0002.  Covered in `typechecker_self_test.l` and two reject cases.

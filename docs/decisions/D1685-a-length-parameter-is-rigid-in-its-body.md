# D1685 - A length parameter is rigid in its body (#10571)

**Status:** shipped.  Refines D167 item 6 and D169.

## Context

A value generic parameter that sizes an array was a wildcard in most checks:
`array[N, T]` accepted any length at a declared type, `array[N, T]` equalled
`array[M, T]`, and binding a call's lengths looked only at literal ones.  Only
protected types are checked again per length, so a function or a record's method
could pass a length-2 array where a call said 3 and panic at run time, or stop
with I0002.

## Decision

1. Inside its body a length parameter equals only itself: declared types,
   assignments and returns reject a literal or another parameter's length, and
   `typeEquiv` compares the parameters of two symbolic lengths.
2. A call binds a callee's length to a caller's length parameter as to a number,
   so two different bindings are T0043, including against an explicit length.
3. In a function or a record's method, an explicit length of a call that is an
   expression over a length parameter is T0160: nothing checks it once the
   length is known.  A protected type is specialised and checked per length, so
   it keeps such expressions and reports M0007.

Census: compiler, stdlib and ecosystem libraries.

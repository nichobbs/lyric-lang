# D1476 — The arity of a closed generic host type is read from its head, not from its type arguments (#10131)

**Status:** shipped

An `@externTarget` stub on a closed generic host type, such as
`extern type IntList = "System.Collections.Generic.List`1[System.Int32]"` with
`@externTarget("System.Collections.Generic.List`1[System.Int32]..ctor")`, built a
PE that failed to load with `BadImageFormatException: The signature is incorrect`
at the first wrapper that was called, on the TIR path and the AST path alike (the
AST path additionally refused the program with F0026 before D1474).

**Cause.** `genericArityOfName` found the last backtick of the type name and
summed every digit after it. For `List`1[System.Int32]` that is `1`, `3`, `2`,
an arity of 132 (`[System.String]` has no digits, which is why a closed
`List<string>` worked and `List<int>` did not). The member emitter
(`emitGenericExternMember`) then asked the metadata reader for a member of a
132-parameter type, found none, and the stub fell back to a member reference on
the open `List`1` TypeRef with a signature of concrete types, which ECMA-335
section II.22.25 forbids.

**Decision.** The arity is read from the type's head: the name is first stripped
of its `[...]` instantiation, so the digits of the type arguments, and a
backtick inside them (`Dictionary`2[List`1[X],Y]`), are not the arity. No change
to the emitter was needed: with the right arity the existing closed-generic
TypeSpec path (concrete type arguments recovered from the bracket suffix) builds
the constructor, methods and property getters.

**Tests.** `msil-via-tir/externgeneric_closed.l` (a constructor, a method and a
property getter of `List<int>`, specified output, no TIR fallback), and the
reproduction from #10131 verified with `ilverify`.

**Not covered.** A function-typed parameter of such a member whose delegate has a
value-type result (`List<int>.FindIndex(Predicate<int>)`) still builds a
`Func<int, bool>` and fails at run time with an `InvalidCastException`; that is
the delegate side of instance members of closed generic host types, not the
constructor, and is reported separately.

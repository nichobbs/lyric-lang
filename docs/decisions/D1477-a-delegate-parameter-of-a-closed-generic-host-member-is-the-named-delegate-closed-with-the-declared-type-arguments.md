# D1477 — A delegate parameter of a closed generic host member is the named delegate, closed with the declared type arguments (#10135)

**Status:** shipped

`List<int>.FindIndex(Predicate<int>)` declared as an `@externTarget` stub on
`List`1[System.Int32]` built its lambda argument as a `Func<int,bool>` and threw
`InvalidCastException` to `Predicate<int>` at run time (found while fixing #10131,
D1476, whose arity fix let the stub load at all).

**Cause.** The delegate slot of a parameter (`externDelegateSlotOfInfoMsil`) takes
the member's `Predicate<!0>` from metadata, where `!0` is the declaring type's
own parameter. It closed `!0` from the receiver's or constructed result's
Lyric type (a `List[E]` or `Dictionary[K, V]`, D1449) or, when the type's
arguments are erased, left it for the erased-`object` mask. A target that names
its arguments (`List`1[System.Int32]`) is neither erased nor a Lyric `List[E]`
receiver, so `!0` stayed open and the slot returned nothing; the lambda then
took the default `Func` shape.

**Decision.** When the target names the declaring type's arguments, each `!N` of
the delegate's arguments is the N-th declared argument
(`closeWithDeclaredArgsMsil`), so `Predicate<!0>` is `Predicate<int>` and the
lambda or re-wrapped function value (D1474) is built as that named delegate with
no erasure mask. The erased and Lyric-collection paths are unchanged.

**Tests.** `msil-via-tir/delegate_adapt.l` gains a `List<int>.FindIndex` call with
a function value and with a lambda (a delegate with a value-type result over a
closed generic host type), with `ilverify` clean output; its census is 13 of 13.

**Not covered.** A type argument that itself contains a backtick
(`Dictionary`2[List`1[X],Y]`) is read by D1476's arity fix but no fixture
exercises it (#10135).

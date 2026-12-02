# D920: a generic interface method's out/inout argument is refused where it is read, with one shared N0007 text

Status: accepted (docs/70 §13 phase 4a; corrects D912 item 4).

## Decision

1. **The refusal moves to the argument loop.** D912 said an `out`/`inout Self` parameter of a method with type parameters of its own stays a named N0007, and checked a `byRefSelf` fact for it. The check was dead: `lowerIfaceCall` reads the arguments of such a call first and returned a plain fallback at the first `out`/`inout` one, so the AST path's slot panic was what the user saw. The argument loop now raises the N0007 itself (`refuseVia`, for an interface-value receiver, as D911 item 2 requires) for any `out`/`inout` argument of that call, a `Self` one included; the `byRefSelf` fact and its check are deleted.
2. **One spelling.** `ifaceNotLowerableMessage(method, interface, why)` in `Lyric.LlvmTir` words every N0007 of a call through an interface value (this one and the async `Self` result of D914). The AST lowering's own message for a missing vtable slot is a different diagnostic and goes with the AST path.

`llvm_self_test_async.l` pins the refusal text.

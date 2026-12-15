# MSIL typed-IR lowering: protected `impl` members, by-reference arguments ahead of `?` and `await`, and scalar forms (docs/70 phase 4c part 25, D1440-D1442)

The strict-mode census over the compiler's self-tests (506 files) after D1432 and D1439 left about 85 refusals. This part lowers four families:

- the members of an `impl` block of a protected type are called and lowered from the typed IR (`protected_iface_impl*`, `protected_byref`, `member_local_shadow`), with `List[Self]` interface methods kept on the AST path (#7602) (D1440);
- the await-hoist pass evaluates an operand that returns (`?`) or awaits before the address of an `out` or `inout` local ahead of it (`inout_receiver`, `named_arg_eval_order`) (D1441);
- `print` of scalars, `Bool` `xor`, `String + <distinct or range subtype>`, `default()` at a type parameter, an erased async generator parameter (D1442).

Fixtures `protected_impl_calls.l`, `byref_before_exit.l` and `scalar_forms.l` in `scripts/ci/msil-via-tir/`.

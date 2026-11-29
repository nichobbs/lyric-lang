# D892: the native TIR lowering takes `==` and `!=` on unions

Status: accepted (docs/70 phase 4a, part 10; D520 slice 55).

## Decision

`a == b` and `a != b` on two values of a union (the case and every payload field, a `String` by its text, a nested union or by-value record structurally, a float by `==` or both `NaN`) lowers to a call of the code generator's synthesised `<union>.eq(i8*, i8*)`, the function the AST path already calls (`ensureUnionEq`, `synthUnionEq`), so the two paths cannot disagree: there is one equality. The lowering records the need in `env.needScans` (kind `unionEq`, key `unionEq|<type>`), the code generator synthesises the function and registers its name in `env.scans` on the retry, as for the list scans; an inline union is spilled to a stack slot and both operands are passed by address.

Records that compare field by field were already lowered (the TIR builder expands the checker's `RecordEqSite`); this adds the union leaf. `==` on a heap record that reaches TIR as one plain `==` stays on the AST path too, and a pointer-identity lowering was tried and dropped: `==` through a type parameter (`func eq[T](a: T, b: T) = a == b`) instantiated at a record that derives `Equals` is the same TIR node as identity `==` on a `var` record, so identity would answer wrongly (`structural_equality_self_test`, `== through a type parameter compares like the bound type`). It needs the record's equality kind carried in TIR (3c). Equality that stays on the AST path, with its census reason: a record that holds a list (`List[Double]` by contents, #8439), `==` on an instance of a generic record (`Box[Int]`, the same family as `==` through a type parameter), and `==` on a record with `var` fields (identity). A union whose case holds a by-value record (`At(p: Vec3)`) lowers and compares correctly.

Covered by `scripts/ci/native-via-tir/unioneq.l` (`==` and `!=`, a `String` payload, a NaN payload, a nested union, an inline and a heap union: the same output from both paths, every function from TIR, a clean AddressSanitizer run in `native-via-tir-e2e.sh`), by `inline_union_self_test.l` (11 cases, no fallback) and `record_eq_self_test.l` through the census.

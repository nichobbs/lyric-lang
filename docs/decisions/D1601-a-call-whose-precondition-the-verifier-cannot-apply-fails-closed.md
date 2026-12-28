# D1601: a call whose precondition the verifier cannot apply fails closed, and sibling-file contracts apply (#10383, docs/70 §10.3)

Status: accepted; implemented.

## Context

A call `vcgen` could not resolve to a callee was an uninterpreted value with no precondition goal. Imported functions the verifier does not admit (`inout` parameters, overloads, record or union types, selector renames, `Std.Core` functions) and every function of another file of the same package took that path, so a `@proof_required` caller was reported fully discharged while violating a `requires:`, and `lyric build --prove` could record it `Proven`.

## Decision

1. A call that reaches no callee, of a name some imported or sibling-file function declares a `requires:` under (bare, package-qualified, alias-qualified or selector-renamed), is `V0033`. It is never silently dropped.
2. A function of another file of the package is applied by its contract, as an imported one is, when the verifier admits it (public or private). One it does not admit fails closed by item 1.
3. An imported or sibling name shared by several functions, one of which has a `requires:`, is applied by none of them: which one a call reaches is the checker's to say.
4. The name test is deliberately by spelling, not by the checker's resolution: a local value of the same name is not affected, and a same-named function of another package without a `requires:` is never the reason for the refusal.

Admitting more callees (record and union types, `inout`, overloads by arity, defaults) narrows item 1 and is tracked in #10383.

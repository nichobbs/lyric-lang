# 2026-12-16 - Members of a closed generic host type from source, lowered from the typed IR (docs/70 phase 4c part 31, D1478)

`pair.Item1`, `p.Equals(q)`, `kv.Key`/`kv.Value` and `task.Result` on values of generic host types (`ValueTuple`, `KeyValuePair`, `ValueTask`, including an `extern type` that spells its instantiation in brackets) are typed with the receiver's type arguments and lowered through a member reference on the closed type. Fixture `scripts/ci/msil-via-tir-hostgeneric` (strict project, `ilverify` clean), run by `scripts/ci/msil-via-tir-e2e.sh`; two checker cases in `typechecker_self_test.l`.

Remaining: constructors and static members of a generic host type (`Vt[Int].new(42)`, docs/48 Q48-001) and a `constrained.` prefix; the strict census and the `strictFor` flip (D1404), tracked on #8613.

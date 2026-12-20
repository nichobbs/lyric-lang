# D1475 — T0222, a hidden bare enum case several enums declare, is reported by the type checker, not by the backends

**Status:** shipped

D312 made a bare enum case that two or more enums declare, with none of them
the current package's, an imported package's or the expected type's, a build
error on every target, and put the check in each backend: `Msil.Codegen`
(`resolveBareEnumCaseOrdinalByScope`), the JVM (`ambiguousBareEnumCaseJvm`, with
`enumcaseambig:`/`enumcasevis:` registry keys) and native
(`resolveBareEnumCase`, a `.__bareambiguous` marker key). Each backend's own
doc said no source program reached it: the type checker rejected such a name
first, as the generic T0020 "unknown name". The JVM and native copies were
called by no compiler code at all, only by their self-tests. docs/70 phase 4c
moves checks that live in a backend into the checker before the backend lowering
is deleted, so the rule moves.

**Decision.** The checker reports T0222 where it reports T0020 for a bare name
no file import makes visible: when the name is a case of two or more enums
(distinct by package and enum name) anywhere in the program, the diagnostic is
T0222, positioned at the reference, with the message naming every declaring
`Package.Enum`. A name that one enum declares, or none, stays T0020. The
MSIL, JVM and native copies are deleted: the MSIL resolver keeps its scope
resolution (own package, then imports) and loses the diagnostic and its span
parameter; the JVM registry keys and the native marker key are gone.

**Tests.** `testdata/reject/bare_enum_case_ambiguous_hidden` (dotnet and JVM
through `scripts/ci/reject-corpus.sh`), two cases in `typechecker_self_test.l`
(code, position and message; a one-declarer case stays T0020). The T0222 cases
of `msil_bare_enum_case_guard_self_test.l`, `enum_case_collision_self_test.l`
(JVM and native resolvers) are replaced by those; the cases that assert which
enum a visible bare case resolves to stay.

**Not changed.** The code is the same (T0222) and the text is close to the old
one; the checker's message no longer mentions registration order. A bare case
with an expected enum type is unaffected.

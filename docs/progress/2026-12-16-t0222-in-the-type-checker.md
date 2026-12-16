# T0222 is reported by the type checker (D1475, docs/70 phase 4c part 26)

The bare-enum-case ambiguity (a case several enums declare, none visible) was
reported by each backend as a backstop behind the checker's T0020. The checker
now reports it itself as T0222, naming every declaring enum, and the MSIL, JVM
and native copies are deleted (the JVM and native ones were reached only from
their tests). Tests: the reject case `bare_enum_case_ambiguous_hidden` and two
`typechecker_self_test.l` cases. docs/01 §9.2 and the book's diagnostics table
now name the checker as the reporter.

# A record's fields are read from its one declaration, so a package restored twice does not double them (docs/70 phase 5b part 4, D1401, #10003)

## Context

`Tir.Mono`'s verifier (D1388, M0007) reported `construct-arity: #413 has 2 field(s) but the construction gives 1` for the carried instances `CpSess.Host::instance[Int]` and `CpSess.Session::start[Int]` of `cross_package_generics_self_test.l` test 15, a program MSIL built correctly (#10003). The entry for `Instance` had the fields `(run, run)` and the one for `Session` `(model, model)`. The two packages are built into one assembly and restored once for each package, which puts each record's declaration in the symbol table twice. `fieldsOfRecord` (the checker, read by the TIR builder's `typeEntries`) walked the whole table and accumulated the fields of every declaration whose id matched, so each field came twice. The backends did not rely on the entry, which is why nothing failed before the verifier judged instances.

## Decision

`fieldsOfRecord` reads the first declaration of the record and stops: a record has one declaration, and a second one in the table is the same declaration registered again.

## Consequences

The carried record entries have their real field lists, and `construct-arity` needs no exemption for instances of carried generics: this decision removes the `construct-arity` exemption D1388 gave carried instances (`isKnownVerifierGap`); D1388 itself is unchanged. Pinned by the unit case "a record of a package imported twice has its fields once" in `typechecker_self_test.l` (before the change `Pair` read as four fields), and by test 15 of `cross_package_generics_self_test.l` once the verifier judges its instances.

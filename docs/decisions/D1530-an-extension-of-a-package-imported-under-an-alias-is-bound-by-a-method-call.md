# D1530 - An extension of a package imported under an alias is bound by a method call (#9071)

**Status:** shipped. Refines D181 item 3 (supersedes its sentence that a package imported under an alias contributes no extensions; the rest of D181 stands).

## Context

D181 item 3 took the extensions a method call `x.m()` can bind from the packages the file's imports reach, in the order a bare name resolves, and said that "a package imported only selectively or under an alias does not contribute extensions". A package imported under an alias (`import Net.Tls as Tls`) therefore had to be imported a second time, whole, for `options.withCertificate(pem)` to bind, which brought every other name of the package into scope and defeated the alias. Every package of the ecosystem imported such packages whole for that reason (#9071).

## Decision

1. A package imported under an alias (`import P as A`) contributes its extensions to a method call, at the same level as a package imported whole. Method syntax carries no qualifier, so the alias cannot name the package at the call; the import is the file's request to use the package, and the alias only controls how its other names are spelled.
2. Two packages tied at that level are T0123, whether imported whole or under an alias, as before.
3. A package imported only selectively (`import P.{a}`) still contributes none. The import names the items the file wants, and an extension is not among them. T0113 for such a call keeps naming the call through the package (`P.T.m(x)`); for an alias it no longer applies, because the extension binds.

## Consequences

The rule is one line in `dotNamedExtensionTier`. The middle end already rewrites a bound extension call into a plain call through the declaring package (D181 item 5), so no backend changes. A call written `A.T.m(x)` through the alias binds as before.

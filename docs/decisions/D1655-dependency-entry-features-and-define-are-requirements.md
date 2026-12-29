# D1655: `features` and `define` on a dependency entry are requirements (docs/76 §8.3)

**Status:** accepted; not implemented. Owner ruling, 2026-12-29. Amends Q-features-001 (docs/24 §8).

## Context

D1564 accepted `features` and `define` keys on a `[dependencies]` entry and docs/76 designed them for native variant selection only. docs/24 §1.1 and Q-features-001 say a consumer cannot toggle the features of a published binary, so their meaning on dotnet and JVM was open.

## Decision

1. On every target the keys are a requirement on the dependency. One manifest works on every target and neither key is ever ignored.
2. A registry dependency on native: the keys take part in choosing the published variant, which must have exactly the settings the build computes (docs/76 §8.3).
3. A registry dependency on dotnet or JVM: the build fails when the published build was not made with every requested feature and define. A published build that does not record its settings fails the same way.
4. To check (3), a package interface records the features and defines its build was made with (format 17). Consumers still accept format 16, which records neither.
5. Feature selection on a published binary stays closed: the keys never change what a published package contains.
6. A path, workspace or git dependency is built from source (docs/24 §2.3). Requested features are enabled in it, added to its defaults and the root's explicit `--features`, and requests from all dependents are unioned. `define` on such an entry is an error: a source dependency takes its defines from its own `[build.define]`.

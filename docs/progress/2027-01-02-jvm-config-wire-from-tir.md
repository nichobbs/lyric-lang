# JVM config and wire classes from the typed IR

The JVM backend builds `config` holder classes and `wire` factory classes from
`TPackage.configs` and `TPackage.wires` instead of the AST items. A range
bound, a default and a field type come from the typed declaration, so aliased
field types need no AST alias resolution. A `config` or `wire` block the typed
IR does not carry is a build error (`J0010`), not a class left out of the jar.
Part of #8894 (docs/70 phase 4b).

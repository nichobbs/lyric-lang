# Aspect `config` is read from the environment (#8715 M8)

`LYRIC_ASPECT_<NAME>_<FIELD>` now overrides an aspect's `config` defaults on
.NET, the JVM and native, a field with no default is required, and
`weaver_ci_test.l`, which no longer compiled and which `weaver_self_test.l`
covers, is gone (D1695).

On .NET, two packages that each declared a `config` block of one name (two
aspects named `Logging`, say) shared one block's values; each now reads its own.

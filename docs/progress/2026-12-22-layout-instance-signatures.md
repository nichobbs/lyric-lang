# A signature or field that names a layout instance builds on dotnet and the JVM (#10291)

`Tir.Mono` makes `Handle[UInt]` a type of its own (D1525), but the signature and field typing of both backends read the written type and gave the reified or erased generic. On dotnet a function, field or type argument naming an instance was refused with I0004; on the JVM a function was refused and a record or union field built a jar that failed verification with `VerifyError` when loaded.

`Lyric.Tir.Build.InstanceTypeIndex` resolves a written application at closed arguments to the instance's class, and MSIL types every such position with it. The JVM types signatures before the monomorphiser runs, so it keeps the slot `Object` (as for a generic member's erased slot) and casts to the instance class where the value is read: parameters and results, record field reads and union case and record patterns. `scripts/ci/{msil,jvm}-via-tir/layoutsig.l` covers both.

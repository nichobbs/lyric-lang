# MSIL lowers types and methods of other packages from TIR (D1119)

Docs/70 phase 4c, part 6, slice 6. `lyric build --target dotnet --via-tir` lowers functions whose parameters, results or locals are opaque, protected, interface or distinct types of other packages (`HttpClient`, `Conn`, `StringBuilder`, `CacheStore`, `WsHandler`, ...) and calls through interfaces and on records of other packages. The two-package fixture `scripts/ci/msil-via-tir-project/` covers an interface across packages. See D1119 and docs/70 section 13, phase 4c.

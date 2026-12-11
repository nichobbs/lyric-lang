# MSIL on TIR: extern stubs over bracket-suffixed aliases (docs/70 phase 4c part 17, D1341)

The five `Std.TcpHost` and `Std.HttpHost` stubs declared with `List<SslApplicationProtocol>` or `IEnumerable<string>` take their closed generic types from TIR and lower from it; a stub that still differs from the AST lowering's now says which part differs.

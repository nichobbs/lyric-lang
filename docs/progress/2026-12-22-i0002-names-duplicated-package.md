# I0002 names a package supplied to the compiler twice (#10315)

A caller of the bridge API that supplies one package name as two entries declaring the same type got `I0002: the builder has no case for a call the checker did not resolve`, with no hint of the cause (the CLI reports `B0065` before it gets that far). The checker now records such packages (`SymbolTable.duplicatedPackages`), and the builder's I0002 messages name them. A package that arrives as several source files with distinct types is not reported. No new diagnostic code.

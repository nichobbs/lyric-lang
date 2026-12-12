# MSIL on TIR: the `internal` accessors of `Std.Tls` in a per-package build (docs/70 phase 4c part 20, D1375)

A per-package build of a sibling kernel (`Std.TcpHost`, `Std.HttpHost`) now registers the `internal` functions of a standard-library package, so `Identity.rawHandle` and `Certificate.rawHandles` have a callee and the five functions that call them lower from TIR. `strictTolerated` loses its `Std.Tls::` reason. Checked by the per-package census and `tcp_host_tls_tests.l`.

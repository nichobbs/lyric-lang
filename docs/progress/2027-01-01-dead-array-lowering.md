# The unused AST array lowering is deleted (#8613)

Part of docs/70 phase 3. The rewrite of array operations and `==` in value-generic record copies fed no backend, since bodies are built from the typed IR. It is deleted with its three files and the seven checker tables only it read (D1722). The per-length re-check that reports M0007 is unchanged.

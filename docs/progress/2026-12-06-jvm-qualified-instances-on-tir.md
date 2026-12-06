# JVM via-TIR: instances at a type written qualified are found under both spellings (docs/70 phase 3c, D1151)

The AST path names an instance by the source's spelling of its type arguments (`concat__Ws_WsEndpoint` for `Ws.WsEndpoint`), the TIR key has only the resolved type, so `Jvm.TirLower` looks up both the bare name and the one with the package's last segment kept (`TirFnName.altName`). Closes the `concat__Ws_WsEndpoint` group of the JVM census (`lyric-web`'s router merge).

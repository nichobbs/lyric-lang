# lyric-web on native: library aspects and panic isolation (#10445)

- The native bridge passed an empty aspect-template map to the weaver, so no `aspect X from Lib.Aspects.Y` instance could be woven for `--target native` (**A0045**). It now collects the templates of every source file and prebuilt library interface, as the dotnet and JVM bridges do.
- lyric-web's native kernel ran request jobs, worker ticks and the accept step unguarded, so a panic ended the server. They now run under `Std.HttpServerHost.runGuarded` (D1509) with the same handling as the `try`/`catch` of the managed targets.
- `scripts/ci/native-backend-self-tests.sh` runs ten of lyric-web's eleven test packages on native instead of seven. The security-aspect package needs native backends for lyric-auth and lyric-resilience (#10467).

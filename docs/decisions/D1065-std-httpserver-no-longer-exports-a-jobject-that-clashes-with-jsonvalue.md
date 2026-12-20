# D1065 - `Std.HttpServer` no longer exports a `JObject` that clashes with `Std.JsonValue.JObject`

**Status:** shipped (#9069 item 5; no source change needed on main)

## Decision

At a7ae078 the JVM kernel `lyric-stdlib/std/_kernel_jvm/http_server.l` was itself `package Std.HttpServer` and declared `extern type JObject = "java.lang.Object"` among its JDK bindings, so a file importing `Std.HttpServer` and `Std.JsonValue` saw two `JObject`s and the case constructor was T0123. D789 (docs/73 S4) replaced that kernel with the shared pure-Lyric driver `lyric-stdlib/std/http_server.l` and deleted the JDK kernel, which removed the extern type with it; the remaining `JObject` extern types (`Std.TcpHost`, `Std.TlsServerContext`, `Std.PluginTrustedHost`) are private to kernel packages and are not part of what `Std.HttpServer` exports.

This entry records that the item was already fixed on main and pins it: `json_value_http_server_import_tests.l` imports both modules (with a case constructor, a pattern and `writeValue` of `JObject`) and runs on dotnet and the JVM beside the other `Std.JsonValue` suites.

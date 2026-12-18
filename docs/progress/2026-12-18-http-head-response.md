# Std.HttpServer answers HEAD with the entity's Content-Length and no body (#9048)

The `respond*` functions wrote the body after the head whatever the request
method, so the only safe HEAD response was an empty body with `Content-Length: 0`.
They now send the headers a GET would (with the entity's length) and no body to a
HEAD request, on HTTP/1.1 (the head alone is written) and on h2 (HEADERS carrying
END_STREAM, no DATA; `H2Exchange.headOnly`). The JVM no longer has its own HEAD
failure since the shared driver (D789). Chunked streaming responses are not
adjusted. Tests: `http_server_tests.l` (HTTP/1.1, three targets) and
`http_client_send_h2_tests.l` (h2, dotnet and JVM) and `http_client_h2_native_tests.l` (h2, native).

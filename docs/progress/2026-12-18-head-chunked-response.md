# A chunked streaming response to HEAD sends its head only (#10172)

Follow-up to the HEAD handling of the buffered `respond*` functions (#9048).
`beginChunkedResponse` now marks the stream `headOnly` for a HEAD request (on
HTTP/1.1 `HttpChunkedStream.headOnly`, on h2 `H2Exchange.headOnly`): the head a
GET would carry is sent, `streamWriteChunk` discards its chunk and reports `Ok`,
and `endChunkedResponse` completes the exchange without the terminating chunk
(HTTP/1.1) or with the stream already ended by the HEADERS frame (h2).
`http_server_tests.l` covers HTTP/1.1 on all three targets;
`http_client_send_h2_tests.l` and `http_client_h2_native_tests.l` cover h2.

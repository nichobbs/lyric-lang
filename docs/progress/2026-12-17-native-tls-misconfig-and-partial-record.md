# Native TLS: mTLS misconfiguration refused before accept (#9379), partial records no longer stall writers (#9356)

- `#9379`: the native `hostAcceptTls` accepted a connection before validating the
  server configuration, so `requireClientCert` with no `clientCa` (#6042) blocked
  in `accept` forever instead of returning `TlsConfigInvalid`. This was the hang in
  `tcp_host_tls_tests.l` (not the mTLS handshake itself). It now validates first,
  as dotnet and the JVM do. The file runs on native from
  `scripts/ci/native-backend-self-tests.sh`.
- `#9356`: `tls_read_impl` held the per-connection lock across `SSL_read` on a
  blocking fd, so a TLS record that arrived in two segments stalled a writer on
  the same connection (an h2 server answering while its reader waited) until the
  rest arrived. The read now flips the fd to non-blocking under the lock, and a
  `WANT_READ` or `WANT_WRITE` waits outside it (`tls_wait_fd`). The regression
  test relays a client's record through a splitting proxy and checks that the
  server's write returns promptly (it took the full 1500 ms hold before). The
  Windows twin has no lock at all and stays with #9348.

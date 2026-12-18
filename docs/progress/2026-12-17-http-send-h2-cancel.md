# Std.Http: send honours the client's HTTP version on dotnet, cancelSource aborts a waiting send on the JVM (#9407)

- dotnet: `HttpClient.DefaultRequestVersion`/`DefaultVersionPolicy` apply only to
  the convenience methods, so `send` and `sendWithCancel` used the request's own
  HTTP/1.1 default and negotiated HTTP/1.1 against h2 servers while `get` and
  `post` negotiated h2. The kernel now stamps the client's version and policy on
  the request before `SendAsync` (docs/61: h2-or-lower by default, `Http11`
  pins).
- JVM: the JDK's synchronous `send` takes no token, so an explicit
  `cancelSource` while a send waited for the response was only seen at the next
  poll point and the late response was returned. A `SendWatchdog` now polls the
  token's flag and interrupts the sending thread, which aborts the request. The
  cancellation is still reported as before (a failed send with the token
  cancelled).

`http_client_send_h2_tests.l` runs on dotnet and the JVM from
`scripts/ci/stdlib-net-tests.sh`. The third item of the issue (a local named
`out` giving only I0001 cascades) is a compiler diagnostic, reported to the
coordinator.

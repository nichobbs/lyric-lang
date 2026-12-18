//! stdlib/tests/http_server_tests.l — runtime tests for the shared
//! `Std.HttpServer` driver (docs/61-https-tls-http-versions.md §6.1/§6.2/§6.3,
//! phase 3.3 of epic #5874, issue #5884; docs/73 slices S3 and S4, D788 and D789).
//!
//! Target neutral: `Std.HttpServer` is one pure-Lyric driver over the sans-IO
//! `Std.HttpEngine` and the `Std.TcpHost` transport on dotnet and the JVM
//! (`--target dotnet` and `--target jvm`; native adopts it in docs/73 S5), so
//! this suite runs unchanged on each. The JVM's TLS-context construction has
//! its own suite (`tls_server_jvm_tests.l`).
//!
//! Coverage: a plaintext GET round trip against the REAL Lyric HTTP client
//! (path/query/method observed by the handler), a POST whose body reaches the
//! handler, keep-alive reuse of one connection for two requests, a
//! concurrent-connection case (four simultaneous raw clients all served), a
//! full server-side TLS handshake + HTTP round trip against the real Lyric
//! HTTPS client, both mTLS outcomes (a client cert that chains to `clientCa`
//! is accepted; a client presenting no cert is rejected at the handshake and
//! the server keeps serving), the `startListenerTls` mTLS-misconfiguration
//! guard (`requireClientCert` with no `clientCa` → `InvalidConfig`), and — the
//! phase-4.4 h2 end-to-end (issue #5889) — HTTP/2 negotiation over ALPN driven
//! through the pure-Lyric `Std.HttpEngine.H2Conn` FSM: a GET and a POST each
//! asserting `HttpResponse.negotiatedVersion() == Http2` with the routed
//! request observed by the handler, plus two multiplexed streams on one h2
//! connection. Both directions of our own stack (the HTTPS client and the
//! pure-Lyric h2 server) verify each other; a `curl --http2` CI smoke
//! (`h2_smoke.l`) is the independent implementation cross-check. Also: the
//! 10 MiB request-body cap (`413`, never dispatched), a chunked h1 response,
//! `takeConnection`, the handshake and idle timeouts, and the h2 send
//! scheduler.
//!
//! Concurrency: the pull-model server needs its accept loop and the request
//! driver to run on separate OS threads (Lyric `spawn` is degenerate-
//! synchronous on `--target dotnet`, D119/D120), so the server's `nextContext`
//! puller runs on a thread from `Std.HttpServerHost.startTask`, the seam the
//! driver itself is written over. The raw-client helpers reuse `Std.TcpHost`
//! directly. The suite declares no extern.
//!
//! Fixtures: the same self-signed CA / server leaf (SAN localhost + 127.0.0.1)
//! / client leaf as `tcp_host_tls_tests.l`, embedded PEM, valid
//! 2026-07-18..2036-07-15.
@test_module
package Std.HttpServer.Tests

import Std.Errors
import Std.Core
import Std.Collections
import Std.Encoding
import Std.String
import Std.Tls
import Std.TcpHost
import Std.HttpServer
import Std.Http
import Std.Testing
// Aliased to name `EngineLimits` for the maxBodyBytes-cap tests without pulling
// `Std.HttpEngine`'s `HttpVersion` cases into scope alongside `Std.Http`'s.
import Std.HttpEngine as Eng
import Std.Environment as Env
import Std.Time
import Std.Parse
import Std.HttpServerHost

val caCertPem = """
-----BEGIN CERTIFICATE-----
MIIDETCCAfmgAwIBAgIUHAnWv6jzrCpsNoAYgRNWauQnnr0wDQYJKoZIhvcNAQEL
BQAwGDEWMBQGA1UEAwwNbHlyaWMtdGVzdC1jYTAeFw0yNjA3MTgwNzQyMzJaFw0z
NjA3MTUwNzQyMzJaMBgxFjAUBgNVBAMMDWx5cmljLXRlc3QtY2EwggEiMA0GCSqG
SIb3DQEBAQUAA4IBDwAwggEKAoIBAQDd9+G8LLfeYkUd2KAdm0BfTrzVJquwm+/K
XIlei1KvQpjK/CIypyBWaQD5Hy/jMORnK1olPSP0kGGCAZo9+usfQmG/f9oHrZK3
a4tsBwo2NSJ3SGrSweCnHQiBC/F5P7b1SOTqFfC9NR5lQk8zHQnWagxkc7C/lXKU
1UeJavjdEgt4c6zbuXdCYCRsgnFfloIw4ilY9oyzg4oCcT1mLKYW2jPcnZs+Xloc
xyfXnWK60WHrDdlL5rAfGWT6Knu0mzpgXUnCFVkN60uDPRc1EJnpy6xEi6qUYns/
FRE8FHzXoSRKQkfN1z5CMaY+PmQfnvlBbWBJZVVBMKFZdCjo5SFDAgMBAAGjUzBR
MB0GA1UdDgQWBBQIcW5jDzQRQrZlYT7RorEGAkccFzAfBgNVHSMEGDAWgBQIcW5j
DzQRQrZlYT7RorEGAkccFzAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUA
A4IBAQBopXJDnAHpdqv1Psx8vAJ6v8RGJS3zuT63j+j/WFUeGQf7UbGW29za+sxr
yu+4RzKSnf29JCuQSEJ5DGjmh2AwPYSGvR6fO8f+h8++w/Ltw/E1wixE17NsFMLX
wXWMXhO2N49ehfGgJWbUMEL91qx/WOxtf8Z2Ljf3bi+xDFSEuiYba0a8VHSLq2WC
VCgisgaVP7oAYKjK1XaMip+a4ThI9HXZ6DsHJmmxEDBpGmikkBNhPbsVo9uuiNR/
c95c0HA4TUKMHXHLPjZrNCbLjM+fllPEH8thxvSHaYAbSYjGi4gg6drmpdjvcJ5F
H9nUvY6o5f2w41gyG0qTNx0tu4ld
-----END CERTIFICATE-----
"""

val serverCertPem = """
-----BEGIN CERTIFICATE-----
MIIDGDCCAgCgAwIBAgIULWRn9gh8NN75EVpn5QgfES55PcMwDQYJKoZIhvcNAQEL
BQAwGDEWMBQGA1UEAwwNbHlyaWMtdGVzdC1jYTAeFw0yNjA3MTgwNzQyMzJaFw0z
NjA3MTUwNzQyMzJaMBQxEjAQBgNVBAMMCWxvY2FsaG9zdDCCASIwDQYJKoZIhvcN
AQEBBQADggEPADCCAQoCggEBAK3jysZKZuOw3iRVHNxhaoKpURK3mq0rNrBiAzGx
5NPDh7UQlSNjIQqWkADKCLe7Yz5EKdPc1GmwY3Lfs9Y9qdxrw9gvFlYWRfXPq4lV
SFPX/OYufRvTlVkDfOuO5SBzZmhFxVJL/ygWeXe9nZRShBQMkpac1daUhsLR57sv
LERej9pT8prMQlGhOBA065OsisOHbiXDA8wCYO6C2ZTZ+WLN/ZdKTfyNoL0lRs/H
mHKNvzjZbRYdjPUyBfqmtFhBgc2mJDSQMrwmntLSh9J2Pe7Nk4fI8snCwucQSgm1
kwMgZYP/rPDaVFn2vagDhCwFIKgE8arb1Zuw77YQAf95EVcCAwEAAaNeMFwwGgYD
VR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMB0GA1UdDgQWBBS394tqWuNElfTcMY6e
ZYEVzqSEmDAfBgNVHSMEGDAWgBQIcW5jDzQRQrZlYT7RorEGAkccFzANBgkqhkiG
9w0BAQsFAAOCAQEAsbKLjP/NLU6nTjZMINgWDh3jmYLYPi1WTza0iQ1/naSDDjRj
StXxbwXLuWAKDAsQEgMqDba86QccWmUrtDMAzVwqr+m20x2fHtI4WWAWbLZdqEje
vgVVRph8ohAXIGbqKzyGBfgoxWmATxJCAM4+MCgU8wHuiz1vndzmEXZ0PQR/aRHm
1YZtwUDbV4T8BKS3RlFn8uk1v5enxUjp+TsrKbdfAfvpRNOhKsIPVhCjOM6RC+QN
li0ylHyST0tfJ7rMv8x4VbqofOQT4QpJuvXWQZHs06VOHU2YvViGfG/bhm/76Ku9
KGnPfvo09kP0A5oO14Q52uRQV5mYBkX5TsZLnw==
-----END CERTIFICATE-----
"""

val serverKeyPem = """
-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCt48rGSmbjsN4k
VRzcYWqCqVESt5qtKzawYgMxseTTw4e1EJUjYyEKlpAAygi3u2M+RCnT3NRpsGNy
37PWPanca8PYLxZWFkX1z6uJVUhT1/zmLn0b05VZA3zrjuUgc2ZoRcVSS/8oFnl3
vZ2UUoQUDJKWnNXWlIbC0ee7LyxEXo/aU/KazEJRoTgQNOuTrIrDh24lwwPMAmDu
gtmU2flizf2XSk38jaC9JUbPx5hyjb842W0WHYz1MgX6prRYQYHNpiQ0kDK8Jp7S
0ofSdj3uzZOHyPLJwsLnEEoJtZMDIGWD/6zw2lRZ9r2oA4QsBSCoBPGq29WbsO+2
EAH/eRFXAgMBAAECggEACKrCaBi8QRwHLnNpkVhvqRyMVGz/UiNFwgvYkekGeUGV
KYKulEl0E6WGfuuS/Klj3G4kUZF/qtbmVgrtWT/QkBJ0+/j42YiZqxNTPvCXvsoU
qlpl1PW6S2n/l3QTWoc18vuLRrtP9+0K19uFF6f3OlKYGdauV9gmUV6J+Mv0nmGt
AEKLVROAg2xdML8WlW0HXmPZtg0ACrR2aE4udV4sq2ulCPEeaAHYCZ7w7p4mzKuh
tdm6BE1nQXtUVLiHDrwB1Hi51bsocwC7tEF3fLgHrx6TEWF6d3937JPzUZLtS8pe
qvJDLNc/aMeydY2EBIH3F14wWQ32B69FwM1YzKNYcQKBgQDv1vM+EIrx4MAaz2e3
qy5PWL8F6m+L7HArwSx7rWc2QJ73yLVlCxvavKK+ToCQljeT1ou5nlRonszUhecE
zX3DXnPV0o+7p9Y7OwG2sjkJmgPjdRFnWuOjcnJrPnEw4kTlzd7A9Cvu9sKsI9Gu
nqtPNKI443th6o8Ug+lfTzLOZwKBgQC5m0ID/8kz/3xR3u7gZwPK//INuHfxXzza
Ps6lagEo+Dr6UZtFGRSqLtQ7L+HcGq+306wwJ4oqf6av537ZzYgtNsPHUCxCtvWe
aV4F5P0uwU/YR/d366TSGXECw7lm5Fd8URMAWwHXiH/zy0eJm8XEViucHXGHvlpx
+f1xgwDvkQKBgCaerTJsRYNnVme6yA+6P83FE5VnR6j3XKSfCYOsy3bf9vkdV6A6
prSVNXuBdpBRsAddP8iW5y6li4QZP7b1Q/AGsI5Yxo5IG2YUPVVm42pZY5Dn0/KZ
nxg9oJEGUAG4HbIHcXwOlVh4YaaIagY9RIaPiiOw9bgxpfJ+v0B6p0q3AoGAM2Hu
6aqDKfj9krCz0r3SB/3JJdE+qzyhXQ3sKVDqV0w5D5lN8dgap25lZKlBzqw4nxxj
W8Vmc5N5MtNUg7lpjJLPqjrgtetundcvp1QYXzw2/XoW4UUEEQHoDkre5cQrEAhl
yUBohyGLwpMxD8BnBI6Sbhqclma1JT5+0lDhDnECgYAwzWxRe9KUwT/MuktbYvBr
hc/u/FLNekzSpyBpofYdPxZFA++6tMnfDHzUYj+c8vTimarL/3eg32tlxVjx2awZ
yRV4a3HFSdOFVQOKw57bMaQA8+M8GZ8RsAusrzDS28gubyjOJBpzz8Rg5RFmUZ1M
Ctkm17tiE4Fcz1p3gfUr4A==
-----END PRIVATE KEY-----
"""

val clientCertPem = """
-----BEGIN CERTIFICATE-----
MIICuzCCAaMCFC1kZ/YIfDTe+RFaZ+UIHxEueT3EMA0GCSqGSIb3DQEBCwUAMBgx
FjAUBgNVBAMMDWx5cmljLXRlc3QtY2EwHhcNMjYwNzE4MDc0MjMyWhcNMzYwNzE1
MDc0MjMyWjAcMRowGAYDVQQDDBFseXJpYy10ZXN0LWNsaWVudDCCASIwDQYJKoZI
hvcNAQEBBQADggEPADCCAQoCggEBANGf5N8qES33noFWxMoIUj/lMLR2Cvj8DBge
gog1e0VlPXVMcAtFl4+6rkbhEADG7EBMH+sSCXA0uLAoS/ZjZ7lwL+boRf8R84sH
sUiCeLcvz7Grqzusgu2z8xqfXPVnU5s0W1l6mOe6djBouWQPOb2jv+ENH6cz7Udn
9mTbGTw8tm30P2RJBSNd++ahcLeiEHH9yT2WIznlMbdjMeM1txkcp9rx9wOCkgYv
sDtqW0R8vJBU7eYvOg3rQhJYG+36pG4aSGN0hk5ToXr1KXUqBfG5bihkIXtRmyUz
RkdbAcHcNgpw6MWReqkKo5S3fyNbPkBfsdTiy8UX3bcAHObVC1cCAwEAATANBgkq
hkiG9w0BAQsFAAOCAQEAX/DpZQz7RRocRV2pdmlYTv1C94DMVMjFx7yhqwVUwq1o
C6wRQbF0hftejS96lp+yvGho8xqSiXNoMpvYrKJ6irs04CdvbPA5EKfBpGkX67C9
XMnnoy33NNHuHXWgFdaNcQu0RexClCNdrt7GhZhSdHMaFqShapxM6IRga7mAaLoH
aoSVJHUqcvSp6emabapa1mBQGDmQvChIlId8goTyT7jiMLEGHIkx6UU5lOGpoaNw
sKS14qcf1mfWrCj7x55Q+FZyBhZMNhYwTk3TgmcHyNF9iuuUYWrzYwMa6HIUCFOM
obXTzZgP3SUsl/eCQ4VUOxHGhgJk3QeWkU3Q/EpqbA==
-----END CERTIFICATE-----
"""

val clientKeyPem = """
-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQDRn+TfKhEt956B
VsTKCFI/5TC0dgr4/AwYHoKINXtFZT11THALRZePuq5G4RAAxuxATB/rEglwNLiw
KEv2Y2e5cC/m6EX/EfOLB7FIgni3L8+xq6s7rILts/Man1z1Z1ObNFtZepjnunYw
aLlkDzm9o7/hDR+nM+1HZ/Zk2xk8PLZt9D9kSQUjXfvmoXC3ohBx/ck9liM55TG3
YzHjNbcZHKfa8fcDgpIGL7A7altEfLyQVO3mLzoN60ISWBvt+qRuGkhjdIZOU6F6
9Sl1KgXxuW4oZCF7UZslM0ZHWwHB3DYKcOjFkXqpCqOUt38jWz5AX7HU4svFF923
ABzm1QtXAgMBAAECggEAZ6n8W5Yol8RYONsJh2W1Ew8K1nt3sqimbHkOEUDtfKRz
z6Gk2RYpvPTTQY8ERHYbGDLtJ+ksDLatzMOoyShgf5ZowfaEwv6EI3GC7PpEq0a0
Hcdo7yJBPz7ZzoUXye42rM6oDChyHEqcLxVi9QYIhm1Hswoz6JJn2YOimD63jI8O
bCUJvkj1RDnXo1Ps4ZFz9dCHPxwjSnPci86Xhoj6YTM8bu4P1Sckt9BOC02busi4
2esHJaltCZrUrWTV9WKGMR0JD1haLblKS9zFO9fxHadEXOdsue+LxbnorTlr4sM1
I9aXCn7v0GiuIM965YwOzzn29mXRtY6TQqEATJvmXQKBgQDuTuWwmONbfQ1yau5e
iWMK7877OH+mi+U33TpxEpTwMOmIbLSbx7fICylQ5/Kd83yhUlGDawUsNYNnIPlR
kBnW8RsoIdV8+9V9ClA5l3acDt3sCnAvnBq8CIcqoGbaneZh5u9YGuMJObut+v20
Fa619R1kmbMOhkHuqZ0F3neiJQKBgQDhL9uxjx5vDNJrh3blOVhwpLWHOoptmphS
izpomUzO5jpedW+FNOuXG6CjrbEh/zMYyNmB+ZX8vnJp83SawhiGZp8AsHKc2otB
H60HVjWUiR5nceiClc24MBwvwPzfV3/+TYG9ZcqKgtm0HlgCxaz4z9QNEL9QJohL
+TsdNnQYywKBgCPT7spvIfd2RJhIJVBHPYG+bhLs+pwSekK82vV3Ardd0y50kW6+
Rw4nR23ngV1n5vvmAWVNqLhtzzSpC3LMxGXBWADfnVYuEnm7HDacY/OwdILxSs6N
nKNacN/iv7Pse1+Ktb88Q5f2exX8Hzp87AhlMqcWSIpNewojq/ze5oOVAoGAJ60B
/V/lEdXlgTKl/S9EaNxsa34iA7u4WNrVGLbh9JZV9GymkIbJd59Th2NEEWRggV5q
DF+IULbRe998TQQjxBJys3FjUEWlQX0uRFupJxmdtMY6HD/+thQr8zICm+tTzt+j
G1bC//KcHwM1qI9hsZkUmJS50Ippe1FXXAdLH08CgYBO41JwRNJaZCoE3ybo3XKh
tbYCFT458nxl/ZrHZjr3kjUBZEimCluZAUlwIeEhQmzwug2Xf2VhK9yMWEKhuCde
NtEFaGPfi4wMI6uEgimdwdqxDiEFEZtjYcFOvClHVH9nAT7ZyYZzjOvpC+PJ1rPz
BYr/w9ucuC11rYllBCEkxQ==
-----END PRIVATE KEY-----
"""

// The tests' background threads come from the `Std.HttpServerHost` seam
// (`startTask`, `Semaphore`, `Mutex`), the same primitives the driver itself is
// written over, so the suite has no extern of its own and runs unchanged on
// every target whose `Std.HttpServer` is the shared driver (`spawn` is
// degenerate-synchronous on `--target dotnet`, D119/D120, so it cannot be used
// to put the puller beside the client).
//
// `Task` is a started thread: `done` is posted once when its work has ended,
// and `failure` holds the panic message when it panicked, which `taskWait`
// re-raises on the waiting thread (the behaviour `Task.Wait` had).
ref record Task {
  done: Semaphore
  var failure: String
}

func taskRun(work: in () -> Unit): Task {
  val t = Task(done = newSem(0), failure = "")
  startTask({ -> runGuarded(work, { m -> t.failure = m }); semPost(t.done) })
  t
}

func taskWait(t: in Task): Unit {
  semWait(t.done)
  semPost(t.done)
  if t.failure.length > 0 {
    panic("background task failed: " + t.failure)
  }
}

func threadSleep(ms: in Int): Unit {
  sleepMillis(ms)
}

// Thread-safe accumulator for the tests whose background clients and pullers
// record their outcome concurrently; drained single-threaded after the
// producers join (#6079).
ref record ConcQueue[T] {
  guard: Mutex
  items: List[T]
}

func newConcQueue[T](): ConcQueue[T] {
  ConcQueue(guard = newMutex(), items = newList())
}

func concEnqueue[T](q: in ConcQueue[T], item: in T): Unit {
  lock(q.guard)
  q.items.add(item)
  unlock(q.guard)
}

// The oldest item, removed, or `None` when the queue is empty.
func concPop[T](q: in ConcQueue[T]): Option[T] {
  lock(q.guard)
  val r: Option[T] = if q.items.count > 0 {
    val head = q.items[0]
    q.items.removeAt(0)
    Some(value = head)
  } else {
    None
  }
  unlock(q.guard)
  r
}

func serverIdentity(): Identity {
  match Identity.fromPem(serverCertPem, serverKeyPem) {
    case Ok(id) -> id
    case Err(e) -> panic("server identity load failed: " + TlsError.message(e))
  }
}

func caCertificate(): Certificate {
  match Certificate.fromPem(caCertPem) {
    case Ok(c) -> c
    case Err(e) -> panic("ca load failed: " + TlsError.message(e))
  }
}

func clientIdentity(): Identity {
  match Identity.fromPem(clientCertPem, clientKeyPem) {
    case Ok(id) -> id
    case Err(e) -> panic("client identity load failed: " + TlsError.message(e))
  }
}

// The request-puller loop: serve exactly `n` requests, echoing the observed
// method/path/query/body so the client can assert them, then return.
func serveN(l: in HttpListener, n: in Int): Unit {
  var i = 0
  while i < n {
    val ctx = nextContext(l)
    val reply = "m=" + requestMethod(ctx) + ";path=" + requestPath(ctx) + ";q=" + requestQuery(ctx) + ";body=" +
      requestBody(ctx)
    respondText(ctx, 200, reply)
    i = i + 1
  }
}

// A small `EngineLimits` capping request bodies at `maxBodyBytes` bytes (other
// limits at their defaults) for the h2 body-cap tests.
func smallBodyLimits(maxBodyBytes: in Int): Eng.EngineLimits {
  Eng.EngineLimits(
    maxRequestLineLength = 8192,
    maxHeaderCount = 100,
    maxHeaderLineLength = 8192,
    maxTotalHeaderBytes = 65536,
    maxBodyBytes = maxBodyBytes
  )
}

// A deterministic ASCII string of exactly `n` bytes: the digit cycle 0-9 repeated.
func makeBody(n: in Int): String {
  var s = ""
  while s.length < n {
    s = s + "0123456789"
  }
  s.substring(0, n)
}

// Puller that serves one request with a large plaintext body, exercising the
// multi-frame DATA split + flow-control window pump on the send side.
func serveLargeBody(l: in HttpListener, body: in String): Unit {
  val ctx = nextContext(l)
  respondText(ctx, 200, body)
}

// Puller that records the path of every request the handler is actually
// dispatched, into a thread-safe queue, then echoes it. Used to prove a
// maxBodyBytes-rejected request never reaches the handler.
func serveRecording(l: in HttpListener, dispatched: in ConcQueue[String], n: in Int): Unit {
  var i = 0
  while i < n {
    val ctx = nextContext(l)
    concEnqueue(dispatched, requestPath(ctx))
    respondText(ctx, 200, "handled " + requestPath(ctx))
    i = i + 1
  }
}

// Puller that serves one request as a chunked response of three chunks (buffered
// then flushed as one h2 response, #6107), exercising the h2 chunked path.
func serveChunked(l: in HttpListener): Unit {
  val ctx = nextContext(l)
  val headers: Map[String, String] = newMap()
  val s = beginChunkedResponse(ctx, 200, "text/plain; charset=utf-8", headers)
  val _1 = streamWriteChunk(s, encodeUtf8("chunk-A;"), 0, 8)
  val _2 = streamWriteChunk(s, encodeUtf8("chunk-B;"), 0, 8)
  val _3 = streamWriteChunk(s, encodeUtf8("chunk-C"), 0, 7)
  endChunkedResponse(ctx, s)
}

// Puller that echoes the merged value `requestHeaders` reports for `X-Dup`.
func serveDupHeaders(l: in HttpListener): Unit {
  val ctx = nextContext(l)
  val merged = match mapGet(requestHeaders(ctx), "X-Dup") { case Some(v) -> v; case None -> "<none>" }
  respondText(ctx, 200, "x-dup=" + merged + ";")
}

func joined(parts: in List[String]): String {
  var s = ""
  var i = 0
  while i < parts.count {
    s = s + parts[i]
    i = i + 1
  }
  s
}

// Read from a raw connection until `marker` appears (bounded).
func readInto(conn: in Conn, acc: in List[String], marker: in String): Bool {
  var tries = 0
  var done = false
  while tries < 400 and not done {
    val r = hostRead(conn, 4096)
    match r {
      case Ok(b) -> {
        if b.length == 0 {
          done = true
        }
        val dec = tryDecodeUtf8(b)
        match dec {
          case Some(s) -> acc.add(s)
          case None -> ()
        }
      }
      case Err(_) -> {
        done = true
      }
    }
    if joined(acc).contains(marker) {
      done = true
    }
    tries = tries + 1
  }
  joined(acc).contains(marker)
}

func dial(host: in String, port: in Int): Conn {
  val r = hostConnect(host, port, 0)
  match r {
    case Ok(c) -> c
    case Err(e) -> panic("connect failed: " + TcpError.message(e))
  }
}

func rawRequest(host: in String, port: in Int, reqText: in String, marker: in String): String {
  val conn = dial(host, port)
  val _ = hostWrite(conn, encodeUtf8(reqText))
  val acc: List[String] = newList()
  val _ = readInto(conn, acc, marker)
  hostClose(conn)
  joined(acc)
}

// One concurrent raw client: GET /<tag>, record "ok:<tag>" on success. Writes
// to a thread-safe `ConcurrentQueue` since this runs on a background task
// alongside the other clients (#6079).
func concurrentClient(port: in Int, tag: in String, results: in ConcQueue[String]): Unit {
  val marker = "path=/" + tag
  val body = rawRequest("127.0.0.1", port, "GET /" + tag + " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", marker)
  if body.contains(marker) {
    concEnqueue(results, "ok:" + tag)
  } else {
    concEnqueue(results, "bad:" + tag)
  }
}

// Drain a ConcurrentQueue[String] into a single-threaded joined string (called
// only after all producer tasks have joined).
func drainConcQueue(results: in ConcQueue[String]): String {
  var acc = ""
  var more = true
  while more {
    match concPop(results) {
      case Some(item) -> {
        acc = acc + item + ";"
      }
      case None -> {
        more = false
      }
    }
  }
  acc
}

// Puller for the `takeConnection` tests: takes over the first request's
// connection and speaks a line protocol on it ("hello" out, then answers
// "ping" with "pong"), or, when the handover is refused, answers 400 with
// the reason. Records the outcome for the test to assert.
func serveTakeover(l: in HttpListener, outcomes: in ConcQueue[String]): Unit {
  val ctx = nextContext(l)
  match takeConnection(ctx) {
    case Ok(conn) -> {
      concEnqueue(outcomes, "taken")
      val _ = hostWrite(
        conn,
        encodeUtf8("HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\nhello\n")
      )
      val acc: List[String] = newList()
      if readInto(conn, acc, "ping") {
        val _ = hostWrite(conn, encodeUtf8("pong\n"));
        ()
      }
      hostClose(conn)
    }
    case Err(reason) -> {
      concEnqueue(outcomes, "refused")
      respondText(ctx, 400, "refused: " + reason)
    }
  }
}

func upgradeRequest(path: in String, version: in String): String {
  "GET " + path + " " + version + "\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: test\r\n\r\n"
}

test "takeConnection hands an HTTP/1.1 connection to the caller, unclosed" {
  val listener = startListener("http://127.0.0.1:19470/")
  val outcomes: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveTakeover(listener, outcomes) })
  threadSleep(100)
  val conn = dial("127.0.0.1", 19470)
  val _ = hostWrite(conn, encodeUtf8(upgradeRequest("/switch", "HTTP/1.1")))
  val acc: List[String] = newList()
  val gotHello = readInto(conn, acc, "hello")
  val _ = hostWrite(conn, encodeUtf8("ping\n"))
  val gotPong = readInto(conn, acc, "pong")
  hostClose(conn)
  taskWait(server)
  // The listener still serves new connections after a handover.
  val server2 = taskRun({ -> serveN(listener, 1) })
  val after = rawRequest(
    "127.0.0.1",
    19470,
    "GET /after HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    "path=/after"
  )
  taskWait(server2)
  stopListener(listener)
  assertEqual(drainConcQueue(outcomes), "taken;", "handover accepted")
  assertTrue(gotHello, "the new owner writes on the connection: " + joined(acc))
  assertTrue(gotPong, "the connection stays open and is no longer parsed as HTTP: " + joined(acc))
  assertTrue(after.contains("path=/after"), "the listener keeps serving: " + after)
}

test "takeConnection refuses an HTTP/1.0 request" {
  val listener = startListener("http://127.0.0.1:19471/")
  val outcomes: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveTakeover(listener, outcomes) })
  threadSleep(100)
  val body = rawRequest("127.0.0.1", 19471, upgradeRequest("/switch", "HTTP/1.0"), "refused")
  taskWait(server)
  stopListener(listener)
  assertEqual(drainConcQueue(outcomes), "refused;", "handover refused")
  assertTrue(body.contains("400"), "answered 400: " + body)
  assertTrue(body.contains("only an HTTP/1.1 connection"), "reason given: " + body)
}

test "takeConnection refuses a request with bytes pipelined after it" {
  val listener = startListener("http://127.0.0.1:19472/")
  val outcomes: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveTakeover(listener, outcomes) })
  threadSleep(100)
  val body = rawRequest("127.0.0.1", 19472, upgradeRequest("/switch", "HTTP/1.1") + "early-bytes", "refused")
  taskWait(server)
  stopListener(listener)
  assertEqual(drainConcQueue(outcomes), "refused;", "handover refused")
  assertTrue(body.contains("sent data after the request"), "reason given: " + body)
}

test "plaintext GET round trip via the Lyric HTTP client" {
  val listener = startListener("http://127.0.0.1:19401/")
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(HttpClientBuilder.new())
  val resp = match await client.get("http://127.0.0.1:19401/hello?name=lyric") {
    case Ok(r) -> r
    case Err(e) -> panic("client GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "plaintext response is 200")
  assertTrue(body.contains("m=GET"), "method observed: " + body)
  assertTrue(body.contains("path=/hello"), "path observed: " + body)
  assertTrue(body.contains("q=name=lyric"), "query observed: " + body)
}

// #9048: a response to HEAD carries the headers a GET would (Content-Length of
// the entity included) and no body.
func serveEntityN(l: in HttpListener, n: in Int): Unit {
  var i = 0
  while i < n {
    val ctx = nextContext(l)
    respondText(ctx, 200, "0123456789")
    i = i + 1
  }
}

test "an HTTP/1.1 HEAD response has the entity's Content-Length and no body" {
  val listener = startListener("http://127.0.0.1:19407/")
  val server = taskRun({ -> serveEntityN(listener, 2) })
  threadSleep(100)
  val head = rawRequest(
    "127.0.0.1",
    19407,
    "HEAD /x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    "NEVER-SEEN-MARKER"
  )
  val get = rawRequest(
    "127.0.0.1",
    19407,
    "GET /x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    "NEVER-SEEN-MARKER"
  )
  taskWait(server)
  stopListener(listener)
  assertTrue(head.startsWith("HTTP/1.1 200"), "HEAD is answered 200: " + head)
  assertTrue(head.contains("Content-Length: 10"), "HEAD reports the entity length: " + head)
  assertTrue(head.endsWith("\r\n\r\n"), "HEAD sends no body after the head: " + head)
  assertFalse(head.contains("0123456789"), "HEAD does not carry the entity")
  assertTrue(get.contains("Content-Length: 10"), "GET reports the same length")
  assertTrue(get.endsWith("0123456789"), "GET carries the entity")
}

test "POST body reaches the handler" {
  val listener = startListener("http://127.0.0.1:19402/")
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val postResp = rawRequest(
    "127.0.0.1",
    19402,
    "POST /submit HTTP/1.1\r\nHost: x\r\nContent-Length: 11\r\nConnection: close\r\n\r\nhello world",
    "body=hello world"
  )
  taskWait(server)
  stopListener(listener)
  assertTrue(postResp.contains("m=POST"), "method POST observed: " + postResp)
  assertTrue(postResp.contains("body=hello world"), "request body delivered: " + postResp)
}

// #7269 (formerly a JVM-only suite): the engine buffers a request body up to
// `EngineLimits.maxBodyBytes` (10 MiB by default) and answers `413` for more,
// without the request ever reaching `nextContext`. Exactly one byte over the
// cap, so the server has read everything the client sent before it answers and
// the client never writes into a reset connection. The `/after` request that
// follows is the first one the puller sees: `/big` was never dispatched.
test "an HTTP/1.1 request body over the 10 MiB cap is answered 413 and never dispatched" {
  val listener = startListener("http://127.0.0.1:19491/")
  val dispatched: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveRecording(listener, dispatched, 1) })
  threadSleep(100)
  val conn = dial("127.0.0.1", 19491)
  hostSetIoTimeout(conn, 20000)
  val total = 10 * 1048576 + 1
  val _ = hostWrite(
    conn,
    encodeUtf8(
      "POST /big HTTP/1.1\r\nHost: x\r\nContent-Length: " + toString(total) + "\r\nConnection: close\r\n\r\n"
    )
  )
  val mib = encodeUtf8(Std.String.repeat("x", 1048576))
  var i = 0
  while i < 10 {
    val _ = hostWrite(conn, mib)
    i = i + 1
  }
  val _ = hostWrite(conn, encodeUtf8("x"))
  val acc: List[String] = newList()
  val got413 = readInto(conn, acc, "413")
  hostClose(conn)
  val after = rawRequest(
    "127.0.0.1",
    19491,
    "GET /after HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    "handled /after"
  )
  taskWait(server)
  stopListener(listener)
  assertTrue(got413, "the over-cap request is answered 413: " + joined(acc))
  assertTrue(joined(acc).startsWith("HTTP/1.1 413"), "status line is 413: " + joined(acc))
  assertEqual(drainConcQueue(dispatched), "/after;", "only the follow-up request reached the handler")
  assertTrue(after.contains("handled /after"), "the listener keeps serving: " + after)
}

test "an HTTP/1.1 chunked response to HEAD sends its head only" {
  val listener = startListener("http://127.0.0.1:19493/")
  val server = taskRun({ -> serveChunked(listener) })
  threadSleep(100)
  val resp = rawRequest(
    "127.0.0.1",
    19493,
    "HEAD /s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    "NEVER-SEEN-MARKER"
  )
  taskWait(server)
  stopListener(listener)
  assertTrue(resp.startsWith("HTTP/1.1 200"), "status 200: " + resp)
  assertTrue(Std.String.toLower(resp).contains("transfer-encoding: chunked"), "the head a GET would carry: " + resp)
  assertTrue(resp.endsWith("\r\n\r\n"), "no chunk and no terminating chunk follow the head: " + resp)
  assertFalse(resp.contains("chunk-A;"), "no chunk body: " + resp)
}

test "an HTTP/1.1 chunked response streams its chunks and ends cleanly" {
  val listener = startListener("http://127.0.0.1:19492/")
  val server = taskRun({ -> serveChunked(listener) })
  threadSleep(100)
  val resp = rawRequest("127.0.0.1", 19492, "GET /s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", "\r\n0\r\n\r\n")
  taskWait(server)
  stopListener(listener)
  assertTrue(resp.contains("200"), "status 200: " + resp)
  assertTrue(Std.String.toLower(resp).contains("transfer-encoding: chunked"), "chunked encoding: " + resp)
  assertTrue(resp.contains("chunk-A;"), "first chunk: " + resp)
  assertTrue(resp.contains("chunk-B;"), "second chunk: " + resp)
  assertTrue(resp.contains("chunk-C"), "third chunk: " + resp)
}

test "repeated request headers are comma-joined by requestHeaders (#7265)" {
  val listener = startListener("http://127.0.0.1:19460/")
  val server = taskRun({ -> serveDupHeaders(listener) })
  threadSleep(100)
  val resp = rawRequest(
    "127.0.0.1",
    19460,
    "GET /dup HTTP/1.1\r\nHost: x\r\nX-Dup: a\r\nX-Dup: b\r\nX-Dup: c\r\nConnection: close\r\n\r\n",
    "x-dup="
  )
  taskWait(server)
  stopListener(listener)
  assertTrue(resp.contains("x-dup=a,b,c;"), "duplicates joined in order: " + resp)
}

test "keep-alive reuses one connection for two requests" {
  val listener = startListener("http://127.0.0.1:19403/")
  val server = taskRun({ -> serveN(listener, 2) })
  threadSleep(100)
  val conn = dial("127.0.0.1", 19403)
  val acc: List[String] = newList()
  val _ = hostWrite(conn, encodeUtf8("GET /first HTTP/1.1\r\nHost: x\r\n\r\n"))
  val got1 = readInto(conn, acc, "path=/first")
  val _ = hostWrite(conn, encodeUtf8("GET /second HTTP/1.1\r\nHost: x\r\n\r\n"))
  val got2 = readInto(conn, acc, "path=/second")
  hostClose(conn)
  taskWait(server)
  stopListener(listener)
  assertTrue(got1, "first response received on the connection")
  assertTrue(got2, "second response received on the SAME (kept-alive) connection")
}

// #7859: two requests arriving in one read are both answered, not just the
// first.
test "two pipelined requests in one write are both answered (#7859)" {
  val listener = startListener("http://127.0.0.1:19430/")
  val server = taskRun({ -> serveN(listener, 2) })
  threadSleep(100)
  val conn = dial("127.0.0.1", 19430)
  hostSetIoTimeout(conn, 10000)
  val acc: List[String] = newList()
  val _ = hostWrite(conn, encodeUtf8("GET /one HTTP/1.1\r\nHost: x\r\n\r\nGET /two HTTP/1.1\r\nHost: x\r\n\r\n"))
  val got1 = readInto(conn, acc, "path=/one")
  val got2 = readInto(conn, acc, "path=/two")
  hostClose(conn)
  taskWait(server)
  stopListener(listener)
  assertTrue(got1, "first pipelined response received: " + joined(acc))
  assertTrue(got2, "second pipelined response received: " + joined(acc))
}

test "concurrent connections are all served" {
  val listener = startListener("http://127.0.0.1:19404/")
  val server = taskRun({ -> serveN(listener, 4) })
  threadSleep(100)
  val results: ConcQueue[String] = newConcQueue()
  val c0 = taskRun({ -> concurrentClient(19404, "c0", results) })
  val c1 = taskRun({ -> concurrentClient(19404, "c1", results) })
  val c2 = taskRun({ -> concurrentClient(19404, "c2", results) })
  val c3 = taskRun({ -> concurrentClient(19404, "c3", results) })
  taskWait(c0)
  taskWait(c1)
  taskWait(c2)
  taskWait(c3)
  taskWait(server)
  stopListener(listener)
  val all = drainConcQueue(results)
  assertTrue(
    all.contains("ok:c0") and all.contains("ok:c1") and all.contains("ok:c2") and all.contains("ok:c3"),
    "all four concurrent connections served: " + all
  )
}

test "TLS GET round trip via the Lyric HTTPS client" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19405, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.get("https://localhost:19405/secure") {
    case Ok(r) -> r
    case Err(e) -> panic("HTTPS GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "TLS-terminated response is 200")
  assertTrue(body.contains("path=/secure"), "path observed over TLS: " + body)
}

test "mTLS accepts a client whose certificate chains to clientCa" {
  val cfg = TlsServerConfig(
    identity = serverIdentity(),
    minVersion = Tls12,
    clientCa = Some(value = caCertificate()),
    requireClientCert = true
  )
  val listener = match startListenerTls("127.0.0.1", 19406, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withClientIdentity(
      HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate()),
      clientIdentity()
    )
  )
  val result = await client.get("https://localhost:19406/")
  taskWait(server)
  stopListener(listener)
  match result {
    case Ok(r) -> assertEqualInt(r.statusCode(), 200, "mTLS client accepted; 200 returned")
    case Err(e) -> panic("mTLS accept: client GET failed: " + HttpError.message(e))
  }
}

test "mTLS rejects a client presenting no certificate" {
  val cfg = TlsServerConfig(
    identity = serverIdentity(),
    minVersion = Tls12,
    clientCa = Some(value = caCertificate()),
    requireClientCert = true
  )
  val listener = match startListenerTls("127.0.0.1", 19407, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  // No puller task: the handshake fails at the accept loop, so no request is
  // ever delivered — the accept loop drops the bad connection and keeps serving.
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val result = await client.get("https://localhost:19407/")
  stopListener(listener)
  match result {
    case Ok(_) -> panic("expected the certless client to be rejected by the mTLS server")
    case Err(_) -> assertTrue(true, "certless client rejected at the TLS handshake")
  }
}

test "HTTP/2 GET negotiates h2 over ALPN and round-trips via the Lyric HTTPS client" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19409, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.get("https://localhost:19409/h2get?x=1") {
    case Ok(r) -> r
    case Err(e) -> panic("h2 GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "h2 response is 200")
  match HttpResponse.negotiatedVersion(resp) {
    case Http2 -> assertTrue(true, "negotiated HTTP/2 over ALPN")
    case _ -> panic("expected HTTP/2 negotiation but got a lower version; body=" + body)
  }
  assertTrue(body.contains("m=GET"), "method observed over h2: " + body)
  assertTrue(body.contains("path=/h2get"), "path observed over h2: " + body)
  assertTrue(body.contains("q=x=1"), "query observed over h2: " + body)
}

// docs/73 S3 (D788): `stopListener` shuts every registered connection down, so
// an idle pooled h2 connection (its connection task parked on the wake signal,
// its reader in a TLS read) ends at once instead of after the 120 s idle timeout
// or the grace period.
test "stopListener ends an idle TLS h2 connection promptly" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19480, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.get("https://localhost:19480/idle") {
    case Ok(r) -> r
    case Err(e) -> panic("h2 GET failed: " + HttpError.message(e))
  }
  val _ = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  // The client keeps its h2 connection pooled and idle.
  val t0 = nowEpochMillis()
  stopListener(listener)
  val took = nowEpochMillis() - t0
  assertTrue(
    took < 2000i64,
    "stop returned without waiting for the idle h2 connection (took " + took.toString() + " ms)"
  )
}

test "HTTP/2 POST body reaches the handler and negotiates h2" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19410, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.post("https://localhost:19410/h2post", "hello h2 body") {
    case Ok(r) -> r
    case Err(e) -> panic("h2 POST failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "h2 POST response is 200")
  match HttpResponse.negotiatedVersion(resp) {
    case Http2 -> assertTrue(true, "negotiated HTTP/2 for the POST")
    case _ -> panic("expected HTTP/2 negotiation for POST; body=" + body)
  }
  assertTrue(body.contains("m=POST"), "method POST observed over h2: " + body)
  assertTrue(body.contains("body=hello h2 body"), "POST body delivered over h2: " + body)
}

test "HTTP/2 serves multiple request streams on one connection" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19411, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 2) })
  threadSleep(100)
  // A single client instance reuses one h2 connection for both requests, so this
  // exercises two multiplexed streams driven through the same H2Conn FSM.
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp1 = match await client.get("https://localhost:19411/first") {
    case Ok(r) -> r
    case Err(e) -> panic("h2 stream 1 failed: " + HttpError.message(e))
  }
  val body1: String = match await resp1.bodyText() {
    case Ok(t) -> t
    case Err(_) -> panic("stream 1 body read failed")
  }
  val resp2 = match await client.get("https://localhost:19411/second") {
    case Ok(r) -> r
    case Err(e) -> panic("h2 stream 2 failed: " + HttpError.message(e))
  }
  val body2: String = match await resp2.bodyText() {
    case Ok(t) -> t
    case Err(_) -> panic("stream 2 body read failed")
  }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp1.statusCode(), 200, "stream 1 is 200")
  assertEqualInt(resp2.statusCode(), 200, "stream 2 is 200")
  match HttpResponse.negotiatedVersion(resp1) {
    case Http2 -> assertTrue(true, "stream 1 is h2")
    case _ -> panic("stream 1 not h2")
  }
  match HttpResponse.negotiatedVersion(resp2) {
    case Http2 -> assertTrue(true, "stream 2 is h2")
    case _ -> panic("stream 2 not h2")
  }
  assertTrue(body1.contains("path=/first"), "stream 1 path: " + body1)
  assertTrue(body2.contains("path=/second"), "stream 2 path: " + body2)
}

test "HTTP/2 request body exceeding maxBodyBytes is rejected (413), not buffered unboundedly" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTlsWithLimits("127.0.0.1", 19412, cfg, smallBodyLimits(1024)) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTlsWithLimits failed: " + TlsListenError.message(e))
  }
  // No puller task: an over-limit request is rejected by the connection task
  // (413, END_STREAM) and never dispatched to `nextContext`.
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.post("https://localhost:19412/big", makeBody(4096)) {
    case Ok(r) -> r
    case Err(e) -> panic("over-limit POST should return 413, not a transport error: " + HttpError.message(e))
  }
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 413, "over-limit h2 request body rejected with 413")
}

test "HTTP/2 request body just under maxBodyBytes is accepted" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTlsWithLimits("127.0.0.1", 19413, cfg, smallBodyLimits(1024)) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTlsWithLimits failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val underBody = makeBody(500)
  val resp = match await client.post("https://localhost:19413/ok", underBody) {
    case Ok(r) -> r
    case Err(e) -> panic("under-cap POST failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "under-cap h2 request body accepted")
  assertTrue(body.contains("body=" + underBody), "the full under-cap body reached the handler")
}

// #6144: a stream rejected for exceeding maxBodyBytes must be TERMINAL — the
// request is never dispatched to the handler and the connection is not corrupted
// (a subsequent request on it still succeeds). The `onH2Data` and `onH2Headers`
// (trailer) paths share the same `isRejectedStream` guard and the same
// `dispatchH2Stream`, so proving the over-cap request never reaches the handler
// here proves the guard for both. (The exact "over-cap DATA without END_STREAM
// then a trailer HEADERS block" frame sequence cannot be driven end-to-end by
// the .NET HttpClient or curl — neither sends h2 *request* trailers — and a raw
// Lyric TLS h2 client is blocked by FFI gaps: `X509Certificate2.CreateFromPem`
// crashes the emitter and the client-side ALPN `List<SslApplicationProtocol>`
// setter hits #6029; the trailer branch is covered by the shared guard + code
// review, not a bespoke raw-frame client.)
test "HTTP/2 over-cap request is never dispatched to the handler and the connection stays healthy" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTlsWithLimits("127.0.0.1", 19416, cfg, smallBodyLimits(1024)) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTlsWithLimits failed: " + TlsListenError.message(e))
  }
  // The handler serves exactly one request — the valid one; the over-cap request
  // must be rejected before it ever reaches `nextContext`.
  val dispatched: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveRecording(listener, dispatched, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  match await client.post("https://localhost:19416/overcap", makeBody(4096)) {
    case Ok(r) -> assertEqualInt(r.statusCode(), 413, "over-cap h2 request is rejected with 413")
    case Err(e) -> panic("over-cap POST should return 413, not a transport error: " + HttpError.message(e))
  }
  // A subsequent valid request must still succeed: the rejection was terminal and
  // raised no connection-level protocol error that would break the connection.
  val okResp = match await client.get("https://localhost:19416/valid") {
    case Ok(r) -> r
    case Err(e) -> panic("post-rejection GET should succeed: " + HttpError.message(e))
  }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(okResp.statusCode(), 200, "the request after a rejection succeeds (connection healthy)")
  val handled = drainConcQueue(dispatched)
  assertTrue(handled.contains("/valid"), "the valid request reached the handler: " + handled)
  assertTrue(not handled.contains("/overcap"), "the over-cap request was NEVER dispatched to the handler: " + handled)
}

test "HTTP/2 large response body spans multiple DATA frames and arrives intact" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19414, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  // 200000 bytes > the 16 KiB max frame size (many DATA frames) and > the 65535
  // initial send window (drives sendH2Body's pumpForWindow + WINDOW_UPDATE).
  val bigResp = makeBody(200000)
  val server = taskRun({ -> serveLargeBody(listener, bigResp) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.get("https://localhost:19414/large") {
    case Ok(r) -> r
    case Err(e) -> panic("large-body GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "large h2 response is 200")
  match HttpResponse.negotiatedVersion(resp) {
    case Http2 -> assertTrue(true, "h2")
    case _ -> panic("expected h2 for large body")
  }
  assertEqualInt(body.length, 200000, "full multi-frame body length received")
  assertTrue(body == bigResp, "multi-frame body content is intact and in order")
}

test "HTTP/2 chunked response body arrives fully" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19415, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveChunked(listener) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val resp = match await client.get("https://localhost:19415/chunked") {
    case Ok(r) -> r
    case Err(e) -> panic("chunked GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "chunked h2 response is 200")
  match HttpResponse.negotiatedVersion(resp) {
    case Http2 -> assertTrue(true, "h2")
    case _ -> panic("expected h2 for chunked")
  }
  assertTrue(body == "chunk-A;chunk-B;chunk-C", "all chunks arrive concatenated in order: " + body)
}

// #6566: `rejectedStreams` (the `413`-rejection terminal marker set) is
// actively pruned once an entry scrolls `h2RejectedStreamRetentionWindow()`
// slots behind the connection's high-water mark, so a client that opens many
// streams, gets each `413`-rejected, and abandons every one (never sending
// END_STREAM/RST_STREAM) cannot grow that bookkeeping without bound —
// mirroring the #6064 fix already shipped for the underlying FSM's own
// per-stream table. Genuinely reproducing "rejected AND abandoned" (as
// opposed to rejected-then-properly-closed, which every real HTTP client
// does) needs a raw h2 frame client that can withhold END_STREAM/RST_STREAM
// indefinitely — blocked by the same FFI gaps the #6144 trailer-HEADERS test
// above documents (`X509Certificate2.CreateFromPem` crashes the emitter;
// the client-side ALPN `List<SslApplicationProtocol>` setter hits #6029).
// The two tests below cover what IS reachable without that raw client: the
// pruning walk's id-distance threshold arithmetic directly (deterministic,
// no sockets — the risk surface an off-by-one bug would actually live in),
// and that adding a prune pass to every h2 batch causes no regression under
// sustained real rejection traffic on one connection.
test "h2RejectedStreamIsReclaimable id-distance threshold matches the documented window" {
  val window = h2RejectedStreamRetentionWindow()
  assertTrue(window > 0, "the retention window is a positive number of stream-id slots")
  // Exactly at the threshold (`highWaterMark - window * 2`) is NOT yet
  // reclaimable — mirrors `pruneClosedStreams`'s own strict `<` (not `<=`)
  // comparison against its threshold.
  val highWaterMark = 1000
  val threshold = highWaterMark - window * 2
  assertFalse(
    h2RejectedStreamIsReclaimable(threshold, highWaterMark, window),
    "an id exactly at the threshold is not yet reclaimable"
  )
  assertTrue(
    h2RejectedStreamIsReclaimable(threshold - 2, highWaterMark, window),
    "the next older client stream id (2 below the threshold) is reclaimable"
  )
  assertFalse(
    h2RejectedStreamIsReclaimable(threshold + 2, highWaterMark, window),
    "the next newer client stream id (2 above the threshold) is not yet reclaimable"
  )
  assertFalse(
    h2RejectedStreamIsReclaimable(highWaterMark, highWaterMark, window),
    "the most recently opened stream id is never reclaimable"
  )
  assertFalse(h2RejectedStreamIsReclaimable(1, 1, window), "a brand-new connection reclaims nothing")
}

test "HTTP/2 connection stays healthy after many sequential over-cap rejections on one connection (#6566)" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTlsWithLimits("127.0.0.1", 19417, cfg, smallBodyLimits(1024)) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTlsWithLimits failed: " + TlsListenError.message(e))
  }
  // No puller for the rejected requests: each is turned away by the
  // connection task itself, exactly as the single-rejection #6144 test above.
  val dispatched: ConcQueue[String] = newConcQueue()
  val server = taskRun({ -> serveRecording(listener, dispatched, 1) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  var i = 0
  while i < 40 {
    match await client.post("https://localhost:19417/overcap/" + toString(i), makeBody(4096)) {
      case Ok(r) -> assertEqualInt(r.statusCode(), 413, "over-cap request " + toString(i) + " rejected with 413")
      case Err(e) -> panic(
        "over-cap POST " + toString(i) + " should return 413, not a transport error: " +
          HttpError.message(e)
      )
    }
    i = i + 1
  }
  // A valid request after 40 rejected-and-properly-closed streams on the same
  // connection must still succeed: `pruneRejectedStreams` running on every
  // batch (new with #6566) must not corrupt or stall the connection.
  val okResp = match await client.get("https://localhost:19417/valid") {
    case Ok(r) -> r
    case Err(e) -> panic("post-rejection GET should succeed after 40 rejections: " + HttpError.message(e))
  }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(okResp.statusCode(), 200, "connection still healthy after many rejections")
  val handled = drainConcQueue(dispatched)
  assertTrue(handled.contains("/valid"), "the valid request reached the handler: " + handled)
}

test "startListenerTls rejects requireClientCert without clientCa" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = true)
  match startListenerTls("127.0.0.1", 19408, cfg) {
    case Ok(_) -> panic("expected InvalidConfig for requireClientCert without clientCa")
    case Err(e) -> match e {
      case InvalidConfig(_) -> assertTrue(true, "mTLS misconfiguration rejected before binding")
      case NotSupportedOnTarget(_) -> panic("unexpected NotSupportedOnTarget on dotnet")
    }
  }
}

// The #6071 concurrent-connection cap is operator-tunable via
// LYRIC_HTTP_MAX_CONNECTIONS (D-progress follow-up to PR #6220's review).
// A full concurrency-timing test would be flaky; this deterministically pins
// the resolution logic that decides the effective cap — a positive value
// overrides, and any value that would defeat the backpressure guarantee
// (zero, negative, non-numeric) falls back to the target's default
// (`defaultMaxConnections`: 1000 on dotnet and native, 10000 on the JVM). Each
// assertion sets the var first, so the block is order-independent (Env has no
// unsetVar). A cap of 1 is the documented backpressure-test seam.
test "resolveMaxConcurrentConnections honours LYRIC_HTTP_MAX_CONNECTIONS with safe fallback (#6071 tunable cap)" {
  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "5")
  assertEqualInt(resolveMaxConcurrentConnections(), 5, "positive override honoured")

  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "4096")
  assertEqualInt(resolveMaxConcurrentConnections(), 4096, "large override honoured")

  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "1")
  assertEqualInt(resolveMaxConcurrentConnections(), 1, "cap of 1 is valid (serializes connections)")

  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "0")
  assertEqualInt(resolveMaxConcurrentConnections(), defaultMaxConnections(), "zero falls back to the target's default")

  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "-3")
  assertEqualInt(resolveMaxConcurrentConnections(), defaultMaxConnections(), "negative falls back to the default")

  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "lots")
  assertEqualInt(resolveMaxConcurrentConnections(), defaultMaxConnections(), "non-numeric falls back to the default")

  // Leave the process-global env in an explicit, obvious state (Env has no
  // unsetVar): set it back to the numeric default so any later test in this
  // module sees a clean, self-explaining value rather than the incidental
  // "lots" left over above.
  Env.setVar("LYRIC_HTTP_MAX_CONNECTIONS", "1000")
  assertEqualInt(resolveMaxConcurrentConnections(), 1000, "explicit default value resolves unchanged")
}

// #7268: the TLS handshake runs on the connection's task, not the accept loop.
// A peer that connects and never sends a ClientHello used to stall the accept
// loop inside `AuthenticateAsServer`, so no later client was ever accepted.
// The handshake timeout is raised well past the test's duration so the silent
// connection is still mid-handshake when the real client arrives.
test "a silent TLS peer does not block other clients' handshakes (#7268)" {
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "30000")
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19418, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val silent = dial("127.0.0.1", 19418)
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val result = await client.get("https://localhost:19418/after-silent")
  taskWait(server)
  hostClose(silent)
  stopListener(listener)
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "10000")
  match result {
    case Ok(r) -> assertEqualInt(r.statusCode(), 200, "client behind a silent peer is served")
    case Err(e) -> panic("HTTPS GET behind a silent peer failed: " + HttpError.message(e))
  }
}

// #7268: a peer that never completes its handshake is closed by the server at
// the handshake timeout. The client's own read timeout is far longer, so an
// EOF (not an Err) proves the server closed the socket.
test "a silent TLS peer is closed at the handshake timeout (#7268)" {
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "300")
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTls("127.0.0.1", 19419, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
  threadSleep(100)
  val silent = dial("127.0.0.1", 19419)
  hostSetIoTimeout(silent, 10000)
  // The server may send a TLS alert record (content type 21) before it closes,
  // as the JVM's `SSLSocket` does when a handshake times out; either way the
  // connection must reach EOF well inside the client's own 10 s timeout.
  var reachedEof = false
  var alertOnly = true
  var failure = ""
  var reads = 0
  while not reachedEof and failure.length == 0 and reads < 8 {
    match hostRead(silent, 64) {
      case Ok(b) -> {
        if b.length == 0 {
          reachedEof = true
        } else if b[0].toInt() != 21 {
          alertOnly = false
        }
      }
      case Err(e) -> {
        failure = TcpError.message(e)
      }
    }
    reads = reads + 1
  }
  hostClose(silent)
  stopListener(listener)
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "10000")
  assertEqual(failure, "", "expected the server to close the silent peer, not fail the read")
  assertTrue(alertOnly, "the server sent nothing but a TLS alert before closing")
  assertTrue(reachedEof, "server closed the silent connection")
}

// #7268: an established connection that goes quiet is closed once it has been
// inactive for the idle timeout, here after one keep-alive request.
test "an idle keep-alive connection is closed at the idle timeout (#7268)" {
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "300")
  val listener = startListener("http://127.0.0.1:19420/")
  val server = taskRun({ -> serveN(listener, 1) })
  threadSleep(100)
  val conn = dial("127.0.0.1", 19420)
  hostSetIoTimeout(conn, 10000)
  val _ = hostWrite(conn, encodeUtf8("GET /idle HTTP/1.1\r\nHost: x\r\n\r\n"))
  val acc: List[String] = newList()
  val gotResponse = readInto(conn, acc, "path=/idle")
  taskWait(server)
  val after = hostRead(conn, 64)
  hostClose(conn)
  stopListener(listener)
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "120000")
  assertTrue(gotResponse, "keep-alive request served: " + joined(acc))
  match after {
    case Ok(b) -> assertEqualInt(b.length, 0, "server closed the idle connection")
    case Err(e) -> panic("expected the server to close the idle connection, got " + TcpError.message(e))
  }
}

test "timeout resolvers honour their environment overrides with safe fallback (#7268)" {
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "2500")
  assertEqualInt(resolveTlsHandshakeTimeoutMs(), 2500, "handshake override honoured")
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "0")
  assertEqualInt(resolveTlsHandshakeTimeoutMs(), 10000, "zero handshake timeout falls back")
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "soon")
  assertEqualInt(resolveTlsHandshakeTimeoutMs(), 10000, "non-numeric handshake timeout falls back")
  Env.setVar("LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS", "10000")

  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "45000")
  assertEqualInt(resolveConnectionIdleTimeoutMs(), 45000, "idle override honoured")
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "86400000")
  assertEqualInt(resolveConnectionIdleTimeoutMs(), 86400000, "one day is the largest accepted value")
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "86400001")
  assertEqualInt(resolveConnectionIdleTimeoutMs(), 120000, "above one day falls back")
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "-1")
  assertEqualInt(resolveConnectionIdleTimeoutMs(), 120000, "negative idle timeout falls back")
  Env.setVar("LYRIC_HTTP_IDLE_TIMEOUT_MS", "120000")
  assertEqualInt(resolveConnectionIdleTimeoutMs(), 120000, "explicit default resolves unchanged")
}

// Puller that answers with the length of the request body it received.
func serveBodyLength(l: in HttpListener): Unit {
  val ctx = nextContext(l)
  respondText(ctx, 200, "len=" + toString(requestBody(ctx).length))
}

// #7269: receive-window credit is returned in half-window top-ups rather than
// per DATA frame. A request body several times the 64 KiB initial stream and
// connection windows only completes if both windows keep being replenished.
test "HTTP/2 request body far larger than the initial window arrives intact" {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  val listener = match startListenerTlsWithLimits("127.0.0.1", 19421, cfg, smallBodyLimits(1048576)) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTlsWithLimits failed: " + TlsListenError.message(e))
  }
  val server = taskRun({ -> serveBodyLength(listener) })
  threadSleep(100)
  val client = HttpClientBuilder.build(
    HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate())
  )
  val payload = Std.String.repeat("0123456789", 50000)
  val resp = match await client.post("https://localhost:19421/big", payload) {
    case Ok(r) -> r
    case Err(e) -> panic("large h2 POST failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("response body read failed") }
  taskWait(server)
  stopListener(listener)
  match HttpResponse.negotiatedVersion(resp) {
    case Http2 -> assertTrue(true, "negotiated HTTP/2")
    case _ -> panic("expected HTTP/2 negotiation; body=" + body)
  }
  assertEqual(body, "len=500000", "every byte of a 500 KB body delivered")
}

// =====================================================================
// #6107: the h2 send scheduler. Handlers answer on their own tasks and the
// connection task interleaves the streams, so these tests need real
// concurrency on both sides (background `Task.Run` threads).
// =====================================================================
// Answers `n` requests, each on its own task. A request for "/slow" sleeps
// `slowMs` first; every other path is answered at once. Joins all handlers.
func serveConcurrently(l: in HttpListener, n: in Int, slowMs: in Int): Unit {
  val handlers: List[Task] = newList()
  var i = 0
  while i < n {
    val ctx = nextContext(l)
    handlers.add(taskRun({ -> handleMaybeSlow(ctx, slowMs) }))
    i = i + 1
  }
  var j = 0
  while j < handlers.count {
    taskWait(handlers[j])
    j = j + 1
  }
}

func handleMaybeSlow(ctx: in HttpContext, slowMs: in Int): Unit {
  if requestPath(ctx) == "/slow" {
    threadSleep(slowMs)
  }
  respondText(ctx, 200, "done " + requestPath(ctx))
}

// One client request on the calling thread: GET `url`, record "<tag>:<body>"
// in `results` when the body has arrived.
async func fetchInto(client: in HttpClient, url: in String, tag: in String, results: in ConcQueue[String]): Unit {
  match await client.get(url) {
    case Ok(r) -> match await r.bodyText() {
      case Ok(t) -> concEnqueue(results, tag + ":" + t)
      case Err(_) -> concEnqueue(results, tag + ":body-error")
    }
    case Err(e) -> concEnqueue(results, tag + ":error " + HttpError.message(e))
  }
}

// A deterministic `n`-byte body for large sizes: `makeBody` grows by repeated
// concatenation, which is quadratic and far too slow for megabytes. `n` must be
// a multiple of 10.
func bigBody(n: in Int): String {
  Std.String.repeat("0123456789", n / 10)
}

func elapsedMs(startNanos: in Long): Int {
  ((monotonicNanos() - startNanos) / 1000000i64).toInt()
}

func tlsListenerOn(port: in Int): HttpListener {
  val cfg = TlsServerConfig(identity = serverIdentity(), minVersion = Tls12, clientCa = None, requireClientCert = false)
  match startListenerTls("127.0.0.1", port, cfg) {
    case Ok(l) -> l
    case Err(e) -> panic("startListenerTls failed: " + TlsListenError.message(e))
  }
}

func trustingClient(): HttpClient {
  HttpClientBuilder.build(HttpClientBuilder.withExclusiveCaCertificate(HttpClientBuilder.new(), caCertificate()))
}

test "HTTP/2 a slow handler does not hold up other streams on the connection (#6107)" {
  val listener = tlsListenerOn(19430)
  val server = taskRun({ -> serveConcurrently(listener, 2, 2500) })
  threadSleep(100)
  val client = trustingClient()
  val results: ConcQueue[String] = newConcQueue()
  val start = monotonicNanos()
  val slowClient = taskRun({ -> fetchInto(client, "https://localhost:19430/slow", "slow", results) })
  // Let the slow stream reach the server first, then ask for a fast one.
  threadSleep(300)
  val fastStart = monotonicNanos()
  fetchInto(client, "https://localhost:19430/fast", "fast", results)
  val fastMs = elapsedMs(fastStart)
  taskWait(slowClient)
  val totalMs = elapsedMs(start)
  taskWait(server)
  stopListener(listener)
  val order = drainConcQueue(results)
  assertEqual(order, "fast:done /fast;slow:done /slow;", "the fast stream finishes before the slow one")
  assertTrue(fastMs < 1500, "the fast stream is not queued behind the slow handler (took " + toString(fastMs) + " ms)")
  assertTrue(totalMs >= 2500, "the slow stream really was slow (" + toString(totalMs) + " ms)")
}

// Answers `n` requests concurrently, each with a body of the size the path
// names ("/<bytes>").
func serveSizedBodies(l: in HttpListener, n: in Int): Unit {
  val handlers: List[Task] = newList()
  var i = 0
  while i < n {
    val ctx = nextContext(l)
    handlers.add(
      taskRun({ -> respondText(ctx, 200, bigBody(parseInt(requestPath(ctx).substring(1, requestPath(ctx).length - 1)))) })
    )
    i = i + 1
  }
  var j = 0
  while j < handlers.count {
    taskWait(handlers[j])
    j = j + 1
  }
}

test "HTTP/2 interleaves large concurrent response bodies and each arrives intact (#6107)" {
  val listener = tlsListenerOn(19431)
  val server = taskRun({ -> serveSizedBodies(listener, 3) })
  threadSleep(100)
  val client = trustingClient()
  val results: ConcQueue[String] = newConcQueue()
  // 300 KB and 1.5 MB responses, well past the 64 KiB initial windows: they
  // only complete if the scheduler keeps feeding every stream as the peer
  // grants window, with no single stream monopolising the connection.
  val a = taskRun({ -> fetchInto(client, "https://localhost:19431/1500000", "big", results) })
  val b = taskRun({ -> fetchInto(client, "https://localhost:19431/300000", "mid", results) })
  val c = taskRun({ -> fetchInto(client, "https://localhost:19431/1000", "small", results) })
  taskWait(a)
  taskWait(b)
  taskWait(c)
  taskWait(server)
  stopListener(listener)
  val all = drainConcQueue(results)
  assertTrue(all.contains("big:" + bigBody(1500000) + ";"), "1.5 MB body intact")
  assertTrue(all.contains("mid:" + bigBody(300000) + ";"), "300 KB body intact")
  assertTrue(all.contains("small:" + bigBody(1000) + ";"), "small body intact")
}

// Streams `count` chunks of `size` bytes each, then ends.
func serveManyChunks(l: in HttpListener, count: in Int, size: in Int): Unit {
  val ctx = nextContext(l)
  val headers: Map[String, String] = newMap()
  val s = beginChunkedResponse(ctx, 200, "text/plain; charset=utf-8", headers)
  val chunk = encodeUtf8(bigBody(size))
  var i = 0
  var failed = false
  while i < count and not failed {
    match streamWriteChunk(s, chunk, 0, size) {
      case Ok(_) -> ()
      case Err(_) -> {
        failed = true
      }
    }
    i = i + 1
  }
  endChunkedResponse(ctx, s)
}

test "HTTP/2 chunked response streams more than the credit and window with backpressure (#6107)" {
  val listener = tlsListenerOn(19432)
  // 200 chunks of 16000 bytes = 3.2 MB through a 32-chunk credit and 64 KiB windows.
  val server = taskRun({ -> serveManyChunks(listener, 200, 16000) })
  threadSleep(100)
  val client = trustingClient()
  val resp = match await client.get("https://localhost:19432/many") {
    case Ok(r) -> r
    case Err(e) -> panic("chunked GET failed: " + HttpError.message(e))
  }
  val body: String = match await resp.bodyText() { case Ok(t) -> t; case Err(_) -> panic("body read failed") }
  taskWait(server)
  stopListener(listener)
  assertEqualInt(resp.statusCode(), 200, "status")
  assertEqualInt(body.length, 3200000, "every chunk arrived")
}

# 61 — HTTPS/TLS and HTTP-version support: client, server, and all three targets

_Specced in D128. Implementation tracked under epic #5874 (one sub-issue per
PR; see §8). The server driver was shared across targets in D788 (docs/73 S3) and adopted by the JVM in D789 (docs/73 S4). Extends `docs/10-stdlib-plan.md` (Std.Http surface),
`docs/44-jvm-production-readiness-plan.md` (JVM parity), and
`docs/native-plan/05-ffi-design.md` (native kernel boundary)._

## 1. Motivation and current state

Lyric's HTTP stack today has a lopsided TLS story: the *clients* on both
managed targets speak HTTPS out of the box (both `System.Net.Http.HttpClient`
and `java.net.http.HttpClient` validate against the platform trust store by
default, and `Url.tryFrom` accepts `https://`), but expose **zero TLS
configuration** — no custom CA, no client certificates, no minimum-version
pin, no development-time escape hatch. The *servers* cannot terminate TLS at
all, and on .NET cannot ever be taught to: the managed `HttpListener` has no
TLS support off-Windows and is HTTP/1.1-only by construction.

| Surface | dotnet | jvm |
|---|---|---|
| Client TLS | Works (platform trust), no config surface | Works (default `SSLContext`), no config surface |
| Client HTTP version | **1.1 only** (`HttpClient` default; the kernel never sets `DefaultRequestVersion`) | **h2 with 1.1 fallback** (JDK default; `_kernel_jvm/http_host.l` never calls `Builder.version()`) |
| Server TLS (`Std.HttpServer`) | Shipped (phase 3.3, #5884): `startListenerTls` over the sans-IO `Std.HttpEngine` + `Std.TcpHost`/`SslStream` transport (identity + `minVersion` + ALPN `http/1.1` + callback-free mTLS); `HttpListener` retired | Shipped (D789, docs/73 S4): the shared driver over `Std.TcpHost` (`SSLSocket`, server `SSLContext` from `Std.TlsServerContext`; identity + `minVersion` + ALPN `h2` then `http/1.1` + mTLS); the JDK `HttpsServer` kernel (phase 2.1, #5880, mTLS #5930) is gone |
| Server TLS (`lyric-web`) | Shipped (phase 3.4, #5885): `Web.serveTls` terminates real TLS via `Std.HttpServer.startListenerTls`, mTLS supported | Shipped (phase 2.2, #5881) on Undertow, mTLS (#6017); since docs/73 S6 (D791) the same `Std.HttpServer.startListenerTls` path as dotnet, h2 over ALPN, mTLS |
| Server HTTP version | 1.1 (`HttpListener` cannot do h2) | `Std.HttpServer`: h1 and h2 (D789, ALPN on TLS); `lyric-web` serves through it too since docs/73 S6 (D791), Undertow is gone |
| native | Client TLS shipped (N9.4, #6105): `_kernel_native/http_host.l` over a hand-rolled HTTP/1.1 client (and, when ALPN selects `h2`, `Std.HttpEngine.H2Client` on the same connection, docs/72 slice 7, D803) + `Std.TcpHost`'s new `hostConnectTls`/`hostUpgradeClientTls`. Server shipped (N9.3, #6104) and, since docs/73 S5 (D790), the shared driver `std/_kernel/http_server.l` over `Std.TcpHost` and the `Std.HttpServerHost` seam (thread-per-connection over `pthread_create`d threads): TLS with server identity, `minVersion` and mTLS, ALPN `h2` then `http/1.1` with HTTP/2 served through `Std.HttpEngine.H2Conn` (closes N9.5/#6106; the Windows server offers HTTP/1.1 only until its transport has a per-connection lock), the `WithLimits` variants, the connection cap and the timeouts, all as on dotnet. | — |

HTTP/3 exists nowhere: on .NET it needs `libmsquic` plus explicit version
policy; on JDK 21 it does not exist in `java.net.http` (JEP 517 is still in
flight upstream).

The client HTTP-version row is itself a finding in the `docs/59` sense: the
two targets silently negotiate different protocol versions for identical
Lyric source. §5 fixes the divergence as part of this design.

## 2. Design decisions (summary)

These were resolved with the project owner (2026-07-16) and are codified in
D128:

1. **Client TLS configuration** lives on `HttpClientBuilder`, backed by a new
   `Std.Tls` module. **PEM is the one cert/key file format** on every target.
2. **Cert/key file paths are runtime-configurable** via `config { }` blocks
   (docs/25 + docs/29 layered precedence) at the library layer, so
   deployments can override paths with environment variables without a
   rebuild.
3. **Insecure skip-verify is dual-key**: it takes both a code opt-in and an
   environment variable to disable verification. Either alone keeps
   verification enabled (see §4 for the full matrix).
4. **Client default HTTP version becomes h2-or-lower via ALPN on both
   targets** — a deliberate .NET behavior change to match the JVM default.
5. **Server TLS config includes mTLS from v1** (require + verify client
   certificates against a configured CA).
6. **JVM server TLS ships first** on the existing stacks (`HttpsServer` for
   `Std.HttpServer`, `addHttpsListener` + `ENABLE_HTTP2` for lyric-web's
   Undertow kernel). The JVM converges onto the shared engine (below) only
   after that engine has parity and performance evidence on .NET —
   Undertow retirement is a tracked issue, not a promise. _Update (D789,
   docs/73 S4): `Std.HttpServer` on the JVM converged onto the shared driver
   and the `HttpsServer` kernel is deleted; the measured evidence is in D789.
   `lyric-web`'s Undertow kernel was deleted in docs/73 S6 (D791): lyric-web
   serves through the shared driver on every target._
7. **The .NET server is replaced by a pure-Lyric sans-IO HTTP protocol
   engine** plus a thin `TcpListener`/`SslStream` transport kernel (§6).
8. **HTTP/2 is TLS-only (ALPN); no h2c.** It is implemented once, in the
   sans-IO engine, and ships on the .NET server first.
9. **HTTP/3 is deferred**: a later opt-in on the .NET client (typed error
   when `libmsquic` is absent); unavailable on JVM until the JDK ships it;
   server-side h3 is not a goal.
10. **Native TLS backend is OpenSSL 3.x, dynamically linked**, behind a
    narrow `lyric_tls_*` seam in `lyric-rt` so an alternative (e.g. mbedTLS
    for static builds) can slot in later (§7).

## 3. Client TLS configuration

### 3.1 `Std.Tls` — shared certificate/key types

A new stdlib module `lyric-stdlib/std/tls.l` with kernel twins
(`_kernel/tls_host.l`, `_kernel_jvm/tls_host.l`) owns certificate and key
loading. Both the client (§3.2) and server (§6.3) configuration surfaces
consume its types, so PEM parsing exists exactly once.

```lyric
package Std.Tls

/// The parsed X.509 certificates of one PEM text (one, or a CA bundle's
/// many), loaded from PEM. Every one is a trust anchor (D610).
pub opaque type Certificate { ... }

/// A certificate plus its private key — a server or client identity.
pub opaque type Identity { ... }

/// Minimum protocol version. TLS 1.2 is the floor; there is no
/// constructor for anything older.
pub enum TlsVersion {
  case Tls12
  case Tls13
}

pub func Certificate.fromPemFile(path: in String): Result[Certificate, TlsError]
pub func Certificate.fromPem(pem: in String): Result[Certificate, TlsError]
pub func Identity.fromPemFiles(certPath: in String, keyPath: in String): Result[Identity, TlsError]
pub func Identity.fromPem(certPem: in String, keyPem: in String): Result[Identity, TlsError]
```

`TlsError` is a typed enum (`FileNotFound`, `PemMalformed`, `KeyMismatch`,
`Unsupported`) — loading failures are data, matching the stdlib's
Result-based error discipline.

**CA bundles (D610, #9146).** `Certificate.fromPem`/`fromPemFile` load every
`CERTIFICATE` block of the text, in order, and every one is a trust anchor
wherever the value is used as a CA (`withCaCertificate`,
`withExclusiveCaCertificate`, `TlsServerConfig.clientCa`), identically on
dotnet, the JVM and native. Text outside the blocks (comments, blank lines,
blocks with another label) is skipped; a block that is malformed or has no END
line is `PemMalformed` with its position ("certificate 2 of 3: ..."), never
skipped; a text with no certificate block is `PemMalformed`. An `Identity` is
a leaf and its key: the first `CERTIFICATE` block of its text is the leaf and
further blocks (a chain file's intermediates) are ignored.

**Why PEM everywhere.** .NET loads PEM natively
(`X509Certificate2.CreateFromPemFile`). On the JVM, `CertificateFactory`
accepts PEM certificates directly, and a private key needs only a
base64→DER decode (pure Lyric, `Std.Encoding` has the base64 half) into
`PKCS8EncodedKeySpec` → `KeyFactory`. No PKCS#12/JKS container juggling, no
per-target format documentation, and PEM is what ACME/Let's Encrypt and
every service mesh hand out. PKCS#12 import can be added later if a real
consumer needs it (open question Q-TLS-006).

Kernel mapping:

| Operation | dotnet | jvm |
|---|---|---|
| Cert parse | `X509Certificate2.CreateFromPem` / `CreateFromPemFile` | `CertificateFactory.getInstance("X.509")` (accepts PEM) |
| Key parse | `CreateFromPemFile(cert, key)` pairs them | pure-Lyric PEM→DER, `PKCS8EncodedKeySpec`, `KeyFactory` (RSA/EC probe) |
| Trust config | `SslClientAuthenticationOptions.RemoteCertificateValidationCallback` over a custom `X509Chain` with `CustomTrustStore` | `TrustManagerFactory` over a `KeyStore` populated with the CA certs |
| Identity config | `SslClientAuthenticationOptions.ClientCertificates` | `KeyManagerFactory` over a `KeyStore` with the key entry |

### 3.2 `HttpClientBuilder` extensions

The existing builder (`std/http.l`) already composes options
(`socketPath` / redirects) as immutable record copies; TLS options extend the
same shape:

```lyric
val client = HttpClientBuilder.new()
    .withCaCertificate(ca)            // Std.Tls.Certificate: ADDITIONAL trust root
    .withExclusiveCaCertificate(ca)   // REPLACES platform trust entirely
    .withClientIdentity(identity)     // Std.Tls.Identity: mTLS
    .withMinTlsVersion(Tls13)
    .withInsecureSkipVerify()         // dual-key, see §4
    .build()
```

- `withCaCertificate` *adds* a trust root alongside the platform store (the
  common "internal CA plus public internet" case). `withExclusiveCaCertificate`
  *replaces* the platform store (the service-mesh case). Distinct names
  rather than a boolean so the more dangerous semantics is visible at the
  call site.
- **Correction from implementation (§8 phase 1.2, #5877):** this
  paragraph originally sketched one `SocketsHttpHandler.SslOptions`
  (`SslClientAuthenticationOptions`) assembly, assuming the trust-callback
  property's delegate-valued FFI shape was identical to `ConnectCallback`'s.
  It is not: `SslClientAuthenticationOptions.RemoteCertificateValidationCallback`
  is a genuinely custom .NET delegate type, whereas `ConnectCallback` is a
  plain `Func<...>` alias in metadata — D122's delegate-bridge FFI only
  constructs `Func`/`Action` instances, so it cannot bind to the former (found
  empirically, filed as #5947). The shipped wiring instead routes through
  `System.Net.Http.HttpClientHandler`'s own `Func<...>`-typed
  `ServerCertificateCustomValidationCallback`/plain `ClientCertificates`/
  `SslProtocols` properties, which need no new FFI capability. The one
  casualty: Unix sockets (which require `SocketsHttpHandler` for
  `ConnectCallback`) combined with any TLS option is unsupported on this
  target until #5947 lands.
- On JVM they lower to `HttpClient.Builder.sslContext(...)` +
  `sslParameters(...)` built from the §3.1 kernel pieces.
- The builder's `build()` stays infallible: `Std.Tls` loading returns
  `Result` *before* the builder is involved, so all fallible work happens at
  the `Certificate`/`Identity` construction site.

### 3.3 Runtime configuration of cert paths

Per decision 2, libraries expose cert/key *paths* through `config { }`
blocks so operators can re-point them per environment without a rebuild
(docs/25 env-var precedence). The stdlib itself stays config-block-free
(config blocks are a consumer-side DI mechanism); the pattern lands in
`lyric-web` (§6.3) and is documented in the book chapter as the idiom for
any application doing outbound mTLS:

```lyric
config HttpTls {
  caCertPath: String = ""        // "" = platform trust only
  clientCertPath: String = ""
  clientKeyPath: String = ""
}
```

with `LYRIC_CONFIG_<APP>_HTTPTLS_CACERTPATH` etc. overriding at startup.

### 3.4 Raw client TLS in `Std.TcpHost` (D799, docs/72 slice 4)

`Std.TcpHost` has a client TLS connect on every target with one signature: `hostConnectTls(host, port, trust, clientIdentity, minVersion, alpnCsv, connectTimeoutMs)` and `hostUpgradeClientTls(conn, sniHost, trust, clientIdentity, minVersion, alpnCsv)`, with `trust` a `Std.Tls.TlsClientTrust` (system default, additive CA, exclusive CA, insecure) and `hostAlpn` reporting the negotiated protocol. dotnet uses `SslStream.AuthenticateAsClient` with a callback-free `CertificateChainPolicy` (exclusive: `CustomRootTrust` over the CA; additive: the platform roots plus the CA; insecure: `AllFlags`), the JVM an `SSLSocket` with `Std.TlsClientContext` and the endpoint identification algorithm set to `HTTPS` explicitly (a raw `SSLSocket` verifies no host name otherwise), native OpenSSL. Hostname verification is on for every trust decision but insecure, and tested on each target. `Std.Http`'s own clients are unchanged.

## 4. The dual-key insecure policy

Disabling certificate verification requires **both** an explicit code opt-in
and an environment variable at runtime:

| `withInsecureSkipVerify()` in code | `LYRIC_TLS_ALLOW_INSECURE=1` in env | Effect |
|---|---|---|
| no | no | Verification enabled (secure default) |
| no | yes | Verification enabled — env var alone is a **no-op** |
| yes | no | Verification enabled, plus a **one-time stderr warning** naming the missing variable |
| yes | yes | Verification disabled for this client only |

Rationale for the warn-not-error cell (owner decision, 2026-07-16): it is a
legitimate workflow to keep `withInsecureSkipVerify()` in code during
development with the env var set locally, and simply *not set* the variable
in production — the deployment becomes secure by dropping one env var, with
no code change or rebuild. Failing loudly would turn that into a production
outage; staying silent would strand a developer who forgot the variable.
The warning is emitted once per constructed client (not per request):

```
[Std.Http] warning: withInsecureSkipVerify() requested but LYRIC_TLS_ALLOW_INSECURE
is not set; TLS certificate verification remains ENABLED.
```

The env var is read at client **build** time, not per request. `Std.TcpHost`'s raw client (`TlsTrustInsecure`, §3.4) executes the decision the caller already resolved through this policy and does not read the environment itself, on every target (native always did; dotnet and the JVM since D799). The same
dual-key policy governs the server's `TlsServerConfig.insecureSkipClientVerify`
(mTLS testing) and the native kernel (via the existing `Std.Environment`
native twin), so the rule is target- and direction-uniform.

`withInsecureSkipVerify` is `@stable` API but its doc comment carries the
policy matrix and a "never in production" warning. It disables *peer chain*
verification and hostname matching together; there is deliberately no
"verify chain but skip hostname" half-measure (that combination is the
classic misconfiguration prior art warns about).

## 5. HTTP versions

### 5.1 Client

New builder knob plus a default change:

```lyric
pub enum HttpVersion {
  case Http11
  case Http2      // h2-or-lower: ALPN-negotiated, falls back to 1.1
  case Http3      // reserved: typed Unsupported error until shipped
}

HttpClientBuilder.withHttpVersion(v: in HttpVersion): HttpClientBuilder
```

- **Default becomes `Http2` (h2-or-lower) on both targets.** On JVM this is
  already the JDK default; on .NET the kernel starts setting
  `DefaultRequestVersion = 2.0` + `DefaultVersionPolicy =
  RequestVersionOrLower` on every constructed client, including the
  process-wide singleton. This only upgrades when the server negotiates h2
  via ALPN (TLS) — plaintext requests stay 1.1 — so it is
  behavior-compatible for existing consumers while closing the cross-target
  divergence. The change is called out in D128 as a deliberate default
  change.
- `Http11` pins down (JVM `Builder.version(HTTP_1_1)`; .NET
  `RequestVersionExact` 1.1).
- `Http3` returns a typed error from `build()`-adjacent validation on JVM
  (JDK has no h3) and is deferred on .NET until the msquic story is settled
  (Q-TLS-002); reserving the enum case now avoids a v1.x surface break.
- `HttpResponse` gains a `negotiatedVersion(): HttpVersion` accessor
  (`response.Version` / `HttpResponse.version()`) so self-tests can assert
  negotiation and callers can log it.

### 5.2 Server

- JVM lyric-web: `UndertowOptions.ENABLE_HTTP2` was set whenever TLS was
  configured (§6.3) — h2 requires ALPN in practice, so it sequences with,
  not before, server TLS. _Since docs/73 S6 (D791) lyric-web has no Undertow
  listener: `Web.serveTls` is `Std.HttpServer.startListenerTls`, which offers
  `h2` then `http/1.1` through ALPN on dotnet and the JVM._
- `com.sun.net.httpserver` was 1.1 only (it cannot do h2); that path's h2 story
  was the engine convergence (decision 6). Done in D789 (docs/73 S4): the JVM
  `Std.HttpServer` is the shared driver and serves h2 over ALPN, and the JDK
  kernel is deleted.
- .NET server h2 arrives via the sans-IO engine (§6.4). `HttpListener` h2 is
  impossible, which is one of the reasons `HttpListener` goes away.
- Server h3 is out of scope for this epic.

## 6. The sans-IO server engine and per-target transports

### 6.1 Architecture

The server splits into two layers:

**Protocol engine** (pure Lyric, no externs, no I/O — package
`Std.HttpEngine`): HTTP/1.1 request parser, response serializer, connection
state machine (keep-alive, pipelining rejection, `Content-Length` and
chunked framing, header limits), and — phase 4 — the entire h2 stack (HPACK,
frame codec, stream multiplexing, flow control, ALPN-selected). The engine
consumes byte slices and emits typed events/output bytes; it never touches a
socket. Precedent: `Std.Xml`/`Std.Yaml` (pure-Lyric parsers, D065) and the
MSIL metadata reader (docs/42) — the hard logic is pure Lyric, only the OS
boundary is kernel. Being sans-IO makes it:

- **exhaustively testable** via `lyric test` with zero network — malformed
  request corpora, split-across-reads framing, header-limit attacks are all
  plain byte-slice unit tests;
- **target-independent** — the JVM convergence (decision 6) and the native
  server become transport-kernel work only;
- **concurrency-agnostic** — thread-per-connection (native), virtual threads
  (JVM), and `scope`/`spawn` structured concurrency (.NET, D119/D120) all
  drive the same engine.

**Transport kernels** (per-target, thin):

| Target | Accept + bytes | TLS |
|---|---|---|
| dotnet | `System.Net.Sockets.TcpListener` / `NetworkStream` (new `_kernel/tcp_host.l`) | `System.Net.Security.SslStream` server-auth (`X509Certificate2` from `Std.Tls`), ALPN via `SslServerAuthenticationOptions.ApplicationProtocols`, mTLS via `ClientCertificateRequired` + a `CertificateChainPolicy` (`CustomRootTrust` over `clientCa`) — the callback-free path, since `RemoteCertificateValidationCallback` is a custom delegate the FFI bridge cannot construct (#5947); see D-progress-697 |
| jvm | `java.net.ServerSocket` / `Socket` (`_kernel_jvm/tcp_host.l`, `Std.TcpHost`, D611); fit to carry a server since D621 (docs/73 S1): per-connection read buffer, a shared write-timeout watchdog, `hostShutdown`; `Std.HttpServer` on the JVM is the shared driver over it since D789 (docs/73 S4) | `SSLSocket` layered over the accepted socket, server `SSLContext` from `Std.TlsServerContext`, ALPN `h2` then `http/1.1`, `setNeedClientAuth` / `setWantClientAuth` |
| native (phase 5) | POSIX sockets in `lyric-rt` | OpenSSL 3.x (§7) |

Using `SslStream` is emphatically **not** the "implement TLS by hand,
multi-year" item docs/23 §"TLS / cert path" rejected — the handshake,
record layer, and crypto stay in the platform library; Lyric owns only the
plaintext byte streams on either side.

### 6.2 Concurrency model (the shared driver)

The accept loop is a background task that starts one task per connection, each
pumping transport bytes through its own engine instance (`Lyric` `spawn`/`scope`
is degenerate-synchronous on dotnet, D119/D120, so the threads come from the
`Std.HttpServerHost` seam: `Task.Run` on dotnet, a virtual thread on the JVM). Since D788 (docs/73 S3) this driver
is one Lyric file, `lyric-stdlib/std/http_server.l`, with no extern: the
seam (`tryStartTask`, `Mutex`, `Semaphore`, `ensureThreadCapacity`,
`defaultMaxConnections`, `acceptOutcome`) is the only per-target part, so the
JVM converged on it in D789 (docs/73 S4, the JDK `com.sun.net.httpserver` kernel
is deleted) and native follows in docs/73 S5, instead of writing their own
accept loops.

**Connection cap and thread capacity.** At most `LYRIC_HTTP_MAX_CONNECTIONS`
connections are served at once (default per target: 1000 on dotnet and native,
10000 on the JVM); the accept loop blocks at the cap and further connections
wait in the OS backlog. On dotnet each connection holds a threadpool thread
blocked in a read (an h2 connection two), so the listener raises the pool
minimum to twice the cap plus 64 once at start: without that the pool's slow
thread injection left every connection past the first few hundred unserved under
a large idle population (D780 defect, fixed in D788).

**Stop (D788, D780 decision 8).** `stopListener` marks the listener stopping,
shuts down every live connection, completes every queued request nobody pulled,
wakes every puller (`nextContext` then panics, `tryNextContext` returns `None`,
neither blocks again), closes the listening socket and returns once the accept
loop and all connection tasks have ended, bounded by `LYRIC_HTTP_STOP_GRACE_MS`
(default 5000). A context a caller still holds stays that caller's obligation.

**Handshake placement and timeouts (#7268).** In the shared driver (every target served by it)
the accept loop only accepts the raw socket; the TLS handshake runs on the
connection's own task/thread, so a peer that connects and never sends a
ClientHello cannot stall other connections. The listener builds its TLS
state once at `startListenerTls` (`Std.TcpHost.hostPrepareServerTls`: the
`SslServerAuthenticationOptions` with a cached `SslStreamCertificateContext`
on dotnet, one shared `SSL_CTX` on native, freed by `stopListener` after
every connection thread is joined), and each connection is upgraded with
`hostUpgradeServerTlsPrepared` under a handshake timeout
(`LYRIC_HTTPS_HANDSHAKE_TIMEOUT_MS`, default 10000). Established connections
get a per-operation inactivity timeout on reads and writes
(`LYRIC_HTTP_IDLE_TIMEOUT_MS`, default 120000) via `hostSetIoTimeout`. Both
overrides accept 1 to 86400000 ms (one day) on both targets; anything else
falls back to the default. The
write timeout is not the same measure on every target: dotnet applies
`SendTimeout` to each blocking send, while the JVM kernel gives a write of up
to 64 KiB one deadline window and larger writes a fresh window per 64 KiB
chunk, so a peer that drains slowly is cut off by the JVM only if one chunk
stalls for the whole timeout. The
JVM runs the same driver, so its handshakes also run off the accept loop, with one
server `SSLContext` per listener and the same two timeouts (the JDK server's own
`sun.net.httpserver.idleInterval` no longer applies).

### 6.3 Public surface

```lyric
// Std.Tls (shared client/server)
pub record TlsServerConfig {
  identity: Identity                    // server cert chain + key (required)
  minVersion: TlsVersion = Tls12
  clientCa: Option[Certificate] = None  // mTLS: CA to verify client certs against
  requireClientCert: Bool = false       // mTLS v1 (decision 5)
}

// Std.HttpServer — TLS twin of startListener; same 12-function surface after it
pub func startListenerTls(host: in String, port: in Int, tls: in TlsServerConfig): Result[HttpListener, TlsListenError]

// lyric-web
pub func serveTls(router: in Router, host: in String, port: in Int, tls: in Std.Tls.TlsServerConfig): Unit
```

`lyric-web` additionally ships a config template (docs/58 `pub config` +
`from`) so cert/key/client-CA paths are env-overridable per decision 2:

```lyric
pub config WebTls from {
  certPath: String
  keyPath: String
  clientCaPath: String = ""
  requireClientCert: Bool = false
}
```

Until phase 3 lands, `serveTls`/`startListenerTls` on **dotnet** return a
typed, documented `TlsListenError` error naming the tracking issue — a
loud tracked gap per the no-silent-skip rule, mirroring how the JVM kernel
rejects `https://` today (but typed, not a panic). On **JVM**,
`startListenerTls` ships for real (phase 2.1, issue #5880, §8) for a
server identity + `minVersion`; requesting mTLS
(`requireClientCert`/`clientCa`) returns the same `TlsListenError` shape
instead — the JVM twin doesn't need phase 3 to work, but mTLS there is
gated on a separate FFI capability (§8, issue #5930), not the phase-3
schedule.

### 6.4 h2 in the engine (phase 4)

TLS-only via ALPN (decision 8): the transport kernel reports the negotiated
protocol (`"h2"` or `"http/1.1"`) and the engine instantiates the matching
connection state machine. Sub-slices (each independently testable pure
Lyric): HPACK codec (RFC 7541, static+dynamic tables, Huffman); frame codec
(RFC 9113 §4); connection/stream FSM + SETTINGS/PING/GOAWAY; flow control
(connection + stream windows). No server push (deprecated in practice); no
prioritization tree (RFC 9113 deprecates RFC 7540 priorities).

**Client role (docs/72 slice 1, D797):** the same `H2Connection` FSM also plays
the client (`newClientConnection`): it frames requests (`openStream`), validates
responses and trailers, and applies GOAWAY and Rapid-Reset rules per role. It is
sans-IO like the server; the transport driver over `Std.TcpHost` is docs/72
slice 5.

The .NET client (which already speaks h2 after §5.1) is the e2e test peer
for the h2 server self-test — both directions of our own stack verify each
other, plus a `curl --http2` smoke in CI for an independent implementation.

**Shipped on dotnet (phase 4.4, D-progress-704, #5889):** `Std.TcpHost`
advertises `h2` ahead of `http/1.1`, and the dotnet `Std.HttpServer` selects the
FSM on `hostAlpn` — `"h2"` drives `Std.HttpEngine.H2Conn`, otherwise HTTP/1.1.
An h2 request stream is dispatched as an ordinary `HttpContext` onto the same
pull surface and its response is HPACK-encoded + framed as flow-controlled DATA
through the H2Conn send path, so `lyric-web` and every server consumer serve h2
with no source change. All h2 FSM mutation and frame writing stay on the single
per-connection task (race-free); the puller only fills a per-stream response
mailbox. **Send scheduler (D296, #6107):** a per-connection reader task moves
socket bytes to the connection task, which wakes on input or on a handler
publishing response state, dispatches completed requests without waiting for
their responses, and writes at most one frame per in-flight stream per pass
(HEADERS, then DATA bounded by the connection and stream send windows). Streams
therefore interleave, a slow handler no longer delays other streams, a response
of any size is delivered as the peer grants window, and chunked responses reach
the wire per chunk (`streamWriteChunk` blocks on a 32-chunk per-stream credit,
and returns `Err` once the peer resets the stream or the connection closes). JVM
h2 was Undertow's own path (phase 2.2, #5881) until docs/73 S6 (D791), when
lyric-web moved onto the shared driver; native is phase 5 (#5890).

### 6.5 JVM convergence criteria (decision 6)

The JVM moves off Undertow/`com.sun` onto the engine only when, on .NET, the
engine has: (a) the full `Std.HttpServer` + lyric-web dispatch test suites
green, (b) the h2 self-tests green, (c) a load-shaped comparison showing
throughput within a documented factor of the `HttpListener` baseline it
replaced. Tracked as its own issue at that point; not scheduled in this
epic's phases.

_Update (docs/73 S0, D780, 2026-11-24):_ criterion (c) is now concrete. The
`HttpListener` baseline no longer exists, and the JVM server being replaced is
Undertow, so the gate is relative to Undertow through lyric-web, measured by
`scripts/ci/http-server-benchmark.sh` on the same runner: at least 60% of its
throughput with p99 within 2x for hello over HTTP/1.1 keep-alive, connection per
request and h2, 50% for 64 KiB bodies, plus the idle-connection, soak and
WebSocket fan-out gates in D780. On the 2026-11-24 container the dotnet engine is
at 167% of Undertow for HTTP/1.1 keep-alive hello and 170% for h2.

_Update (docs/73 S3, D788, 2026-11-26):_ criteria (a) and (b) are met by the
shared driver, which is the dotnet server: 33 `Std.HttpServer` tests, the h2
curl and scheduler smokes and the lyric-web and lyric-ws dotnet suites pass, and
against the pre-refactor figures on the same machine hello keep-alive is at 99%,
connection-per-request 99%, 64 KiB echo 260% and h2 112%.

_Update (docs/73 S5, D790, 2026-11-27):_ native adopts the same driver. On the same
container, `wrk -t4 -c64` and `h2load -c32 -m10`: hello keep-alive 40.6k req/s (the
retired native kernel, same session: 33.9k), connection-per-request 13.6k with no
errors (the old kernel: 0 completed, 1.49M read errors), 64 KiB echo 4.7k (old: 3.3k),
h2 over TLS 33.7k, within 2% of the Undertow figure of D780 (34.4k); 1.23 million
connection-per-request exchanges move the server's RSS from 3.0 MB to 4.5 MB.

## 7. Native target

Native has **no HTTP kernel at all yet**, so "HTTPS on native" decomposes
into a transport kernel (sockets + TLS) feeding the same engine and client
core. Considerations codified now so phase 5 doesn't rediscover them:

1. **Backend: OpenSSL 3.x, dynamically linked** (decision 10). Ubiquitous on
   every Linux distro, system CA-store integration, ALPN, TLS 1.3, built-in
   hostname verification. The `lyric-rt` seam is a narrow set of
   `lyric_tls_*` C functions (context create/free, handshake, read/write,
   shutdown, config setters) so mbedTLS can substitute later for
   static/musl builds without touching Lyric code. Target the 3.x ABI only.
2. **Trust store discovery**: `SSL_CTX_set_default_verify_paths` plus
   honoring `SSL_CERT_FILE`/`SSL_CERT_DIR` covers Linux's per-distro bundle
   paths. macOS policy (bundled CA file vs Security.framework) is open
   (Q-TLS-001).
3. **Hostname verification and SNI are opt-in in OpenSSL** — the kernel
   hard-wires `SSL_set1_host` + SNI on every client connection; only the §4
   dual-key policy can disable it (`Std.Environment`'s native twin already
   reads env vars).
4. **Resource lifetime**: `SSL_CTX`/`SSL` are `NativePtr` resources with
   deterministic free via the ARC destructor rules (`docs/native-plan/04`); the
   ASan-compiled `llvm_*_self_test` discipline catches leaks/double-frees.
5. **Concurrency**: blocking client calls are fine (same shape as the JVM
   lowering); the server starts thread-per-connection over the existing
   pthread kernel (callback trampolines shipped in N4), async via LLVM coro
   later. The sans-IO engine is agnostic to this.
   _Update (docs/73 S3, D788):_ the server's accept loop, connection driver,
   h2 scheduler and stop logic are now shared Lyric over the
   `Std.HttpServerHost` seam, whose native twin is `lyric_thread_spawn_detached`,
   `lyric_mutex_*` and `lyric_sem_*` (D786). The stop contract, including the
   fixes of #6791 to #6806, is written once in the driver and pinned by
   `http_server_stop_tests.l`.
   _Update (docs/73 S5, D790):_ native runs that driver and its own kernel is
   gone, so native serves h2 (ALPN `h2` over OpenSSL, closing N9.5/#6106), the
   `WithLimits` variants and the full surface. Three native transport facts it
   needed: an OpenSSL connection is not safe for one thread reading while another
   writes, which an h2 connection does, so every `SSL_read`/`SSL_write` runs
   under a per-connection lock and a blocking read waits for the socket outside
   it (with `SSL_MODE_AUTO_RETRY` off, so a read never blocks inside the lock for
   the next record); a client that half-closes without `close_notify` is read as
   end of input (`SSL_OP_IGNORE_UNEXPECTED_EOF`), as on the other targets; and
   every socket sets `TCP_NODELAY` (h2 frames are written in pieces: without it
   h2 over TLS served 1.8k requests/s, with it 25k to 34k). The Windows server
   offers `http/1.1` only (Schannel has no such lock yet; D790 lists the follow-up).
   _Update (#9348):_ the Schannel connection now has the same per-connection
   lock (held over `DecryptMessage` and over `EncryptMessage` with its send,
   never while waiting for the peer), so the Windows server offers `h2` too.
   _Update (#10349, D1576):_ OpenSSL is initialised with
   `OPENSSL_INIT_NO_ATEXIT`: a program may return from `main` while server
   threads are inside a handshake, and OpenSSL's exit cleanup freed what they
   used.
6. **Distribution**: dynamic libssl means negotiation behavior varies with
   the host's OpenSSL minor version — documented, not fought. Static
   binaries would switch the seam to mbedTLS (out of scope here).
7. **Windows** (D209): the seam is swapped for Schannel and Winsock
   (`lyric-rt/src/lyric_tls_win32.c`, `lyric_sock_win32.c`), since Windows
   ships no OpenSSL and OpenSSL does not read the Windows certificate store.
   The runtime verifies the chain itself against the Windows roots, the
   pinned anchors, or either, and matches IP-literal hosts against the
   certificate's iPAddress names; private keys are imported into the user's
   CNG key store for the life of a context, because Schannel cannot use an
   in-memory key. `lyric_tls_test.c` runs against both seams.

**Status (D-progress-703, #5890):** the C seam is shipped as
`lyric-rt/src/lyric_tls.c` — `lyric_sock_*` (POSIX socket transport) +
`lyric_tls_*` (OpenSSL 3.x, dlopen'd per item 1). It implements every setter
listed above (context create/free, PEM cert/key load, connect/accept
handshake, read/write/shutdown, ALPN both roles, min-version, mTLS
verify/require, SNI + hostname verification with the §4 insecure override,
system-trust discovery via `SSL_CTX_set_default_verify_paths` +
`SSL_CERT_FILE`/`SSL_CERT_DIR`). Handles are raw resources freed explicitly.
The seam is verified by real loopback OpenSSL handshakes in
`lyric_tls_test.c` (clang + gcc + ASan in CI). The Lyric transport/server/
client layers are banded as Phase N9.2–N9.5 in `docs/native-plan/08-work-items.md`.
Q-TLS-001 (macOS trust) and Q-TLS-004 (resumption/0-RTT) remain open.

**Item 4 status (D-progress-712, D-progress-713):** the ARC-managed lifetime
is realised in the `_kernel_native/tcp_host.l` twin, but NOT via an
`opaque type`'s destructor as originally sketched here. `Conn`/`Listener`
are plain records with package-private fields and an explicit-call
`hostClose`/`hostStopListener` free path instead (matching the dotnet
twin's own explicit-`Dispose`/`Close` contract — that managed target has no
GC-finalizer path either, and `Std.TcpHost` has no JVM twin to compare
against), and the TLS connection handle that must outlive a single call is
a `Long` (an "opaque handle as integer," the JNI `jlong` idiom), not a
`NativePtr[Byte]` — the mode checker's N0100 boundary rejects a raw pointer
stored in a record/union field unconditionally.

This is **not** because `opaque type` itself is unsupported on native.
`Llvm.Codegen.opaqueToRecordDecl` (#6234 part 1, D-progress-713) reshapes
an `OpaqueTypeDecl` into the equivalent `RecordDecl` at item-collection
time (both the single-file and bundled-stdlib collection paths), so an
`opaque type` compiles, constructs, and releases correctly on native with
zero duplicated codegen — verified end to end against `Std.Tls`'s real
`Certificate`/`Identity` opaque types through their public API
(`Certificate.fromPem`/`Identity.fromPem`, `llvm_tls_self_test.l` item B).
The actual, sole remaining reason `Listener`/`Conn` stay plain records is a
separate, still-open gap: no Lyric-level mechanism exists yet for a heap
type's destructor to run CUSTOM cleanup on a raw resource field (a
`@finalize`-style hook that could call `hostClose`/`hostStopListener`'s
underlying free automatically) — #6234 part 2. See D-progress-712 for the
original rationale and D-progress-713 for the `opaque type` codegen fix.

## 8. Phasing and PR breakdown

Each item is one PR, tracked as a sub-issue of epic #5874. Within a phase,
items marked ∥ are independent and can proceed in parallel.

**Phase 1 — client TLS + versions (both managed targets)**
1. `Std.Tls` module: types, PEM loading, kernel twins, self-tests. ∥ with 4.
2. .NET client TLS: `SslOptions` wiring, builder surface, dual-key insecure
   policy, self-test. (After 1.) _Shipped (D-progress-691, #5877):
   `HttpClientBuilder` gains `withCaCertificate`/`withExclusiveCaCertificate`/
   `withClientIdentity`/`withMinTlsVersion`/`withInsecureSkipVerify` plus a
   `tlsConfigSupported()` capability probe; `build()` stays infallible.
   **Design deviation from the issue's literal wording**: wiring routes
   through `System.Net.Http.HttpClientHandler`'s `Func<...>`-typed
   `ServerCertificateCustomValidationCallback`/`ClientCertificates`/
   `SslProtocols`, not `SocketsHttpHandler.SslOptions` as originally
   sketched — `SslClientAuthenticationOptions.RemoteCertificateValidationCallback`
   is a genuinely custom .NET delegate type, and the delegate-bridge FFI
   (Epic #1877/#3923) only constructs `Func`/`Action` instances (found
   empirically while implementing this; filed as #5947). Consequence:
   Unix sockets (which require `SocketsHttpHandler` for `ConnectCallback`)
   combined with any TLS option is not supported on this target until
   #5947 lands — a typed `ConnectionFailed` naming it, never a silent
   no-TLS-config connection. The dual-key insecure-verify policy
   (`resolveInsecureVerifyPolicy`) is `pub` (not build()-internal) so it
   doubles as the pure, directly-testable decision function and is
   reusable by future server-side TLS config. Verified end-to-end against
   a real HTTPS peer in the implementing sandbox (exclusive/additive CA
   trust, both insecure-policy cells, mTLS identity, `Tls13` pin) —
   not part of committed CI (a public-endpoint test is not CI-acceptable);
   the committed suite (`http_tls_client_tests.l`) covers the policy
   matrix, builder composition, and the per-target capability-probe
   design deterministically, with no live TLS peer needed on either
   target.
3. JVM client TLS: `SSLContext` wiring, same surface/policy, self-test.
   (After 1; ∥ with 2.) _Shipped (D-progress-693, #5878):
   `hostSupportsTlsConfig()` flips to `true`; `_kernel_jvm/http_host.l`
   assembles a `KeyStore`/`TrustManagerFactory`/`SSLContext`/`SSLParameters`
   per request instead of the .NET twin's validation-callback shape (JVM's
   `java.net.http.HttpClient` has no such callback). **Design deviations
   from the issue's literal wording**: (1) additive/exclusive CA trust is a
   MERGED/REPLACED `KeyStore` (system trust anchors read via
   `getAcceptedIssuers()`, reflectively, off the default
   `TrustManagerFactory`) rather than a fallback-order decision callback —
   the JDK's own PKIX validator does the chain check, so there is nothing
   for a `resolveTlsValidationDecision`-shaped function to drive on this
   target (it stays declared, unused, for cross-target #5950 test parity);
   (2) building the required reference-typed Java arrays
   (`TrustManager[]`, `Certificate[]`, `String[]`, `Class[]`) and passing
   a JDK-documented `null` (`KeyStore.load`/`TrustManagerFactory.init`)
   needed a `java.lang.reflect.{Method,Array}` bridge — the JVM auto-FFI
   cannot pass a Lyric `slice[T]` for reference `T` as a call argument at
   all (verified empirically; files a fresh instance of the #5931 array-
   erasure class against `TrustManagerFactory.init`/`SSLContext.init`/
   `SSLParameters.setProtocols`/`Proxy.newProxyInstance`, not just the
   `impl <ExternInterface>` case #5931 originally found); (3)
   `withInsecureSkipVerify()`'s all-trusting `X509TrustManager` cannot be
   written as `impl JX509TrustManager for Record` at all — every method
   mentions a `slice[ExternType]` and hits the same erasure gap at compile
   time ("no matching instance or inherited method") — so it is built via
   `java.lang.reflect.Proxy.newProxyInstance` + `impl JInvocationHandler
   for Record` instead (`InvocationHandler.invoke`'s only array parameter
   is genuinely `Object[]`, an exact match for `slice[JObject]`, so it
   needs none of the workarounds); (4) hostname verification cannot be
   disabled on this target through any public API — verified empirically,
   `java.net.http.HttpClient` enforces its own endpoint-identification
   check unconditionally regardless of the supplied `SSLContext`/
   `SSLParameters`, even with the all-trusting proxy trust manager
   installed and `setEndpointIdentificationAlgorithm` explicitly cleared —
   so `withInsecureSkipVerify()` on jvm disables chain trust only, which is
   STRICTER than docs/61 §4's baseline ("disables peer chain verification
   and hostname matching together"), not a gap. Verified end-to-end
   against real live TLS peers in the implementing sandbox (exclusive CA
   correctly rejects a real public-CA-signed site; additive CA correctly
   accepts one while still trusting the extra CA; the insecure path
   accepts a real self-signed peer; a real wrong-hostname peer is rejected
   on every path, insecure included) — not part of committed CI (a
   public-endpoint test is not CI-acceptable); `http_tls_client_tests.l`
   (shared with #5877) covers the policy matrix, builder composition, and
   the now-target-neutral `tlsConfigSupported()`/Unix-socket-behavioural-
   probe deterministically on both targets, with no live TLS peer needed.
4. HTTP-version knob + h2-or-lower default parity + `negotiatedVersion`
   accessor + self-tests on both targets. ∥ with 1. _Shipped
   (D-progress-690, #5879): `HttpVersion` enum + `HttpClientBuilder.withHttpVersion`
   + `HttpResponse.negotiatedVersion()`; every constructed dotnet
   `HttpClientHandle` (including the process-wide singleton) now defaults
   to h2-or-lower; `Http3` refused with a typed `ConnectionFailed` before
   any kernel call. Coverage boundary: real h2-over-TLS negotiation is not
   asserted in CI (no server TLS yet) — only "plaintext stays 1.1" is
   proven against a live listener, per-target (dotnet child-process,
   jvm in-process `scope`/`spawn`) for the same #5329 reason
   `http_roundtrip_self_test.l` already documents._

**Phase 2 — JVM server TLS**
5. `Std.HttpServer` JVM kernel: `HttpsServer` + `SSLContext` from
   `TlsServerConfig`, incl. mTLS; lift the `https://` rejection. (After 1.)
   _Shipped in phase 2.1 (issue #5880) for the non-mTLS case_:
   `startListenerTls` builds a real `HttpsServer` + `KeyManagerFactory`-backed
   `SSLContext` from `TlsServerConfig.identity`/`minVersion`, verified by a
   real TLS handshake + HTTP/1.1 round trip
   (`tls_server_jvm_tests.l`). **mTLS (`requireClientCert`/`clientCa`) did
   NOT ship**: `HttpsServer` only applies `HttpsParameters.setNeedClientAuth`
   through an application-supplied `HttpsConfigurator.configure(...)`
   override, which requires subclassing the concrete `HttpsConfigurator`
   class — Lyric's `impl <ExternInterface> for Record` only implements
   interfaces (verified empirically: attempting it throws
   `IncompatibleClassChangeError` at class-load time), a real FFI gap filed
   as issue #5930. `startListenerTls` rejects any mTLS request with a typed
   `Err(NotSupportedOnTarget(...))` rather than silently ignoring it. Two
   further FFI gaps surfaced and were worked around rather than blocking
   the whole slice: `impl <ExternInterface> for Record` methods with
   `slice[ExternType]` params/returns emit a mismatched `Object[]`
   descriptor (issue #5931), and the JVM auto-FFI cannot pass a
   reference-typed array as a call argument at all — both sidestepped via
   `KeyManagerFactory`/`java.lang.reflect` instead of a custom
   `X509KeyManager` impl (see `_kernel_jvm/http_server.l`'s module header).
   A same-package multi-file split (`_kernel_jvm/`-only file alongside
   `Std.Tls`'s top-level `tls.l`) was also tried for the `SSLContext`
   construction and found to break unrelated static-call resolution at JVM
   runtime — a fourth gap, filed as issue #5932 (**since fixed**, see
   D-progress-889 in `docs/03-decision-log.md` — a first-wins `Jvm.Bridge`
   registry map was silently dropping every bundled file but the first for
   a same-named package; new same-package splits are no longer blocked by
   this); the construction lives in `_kernel_jvm/http_server.l` instead,
   reached through the minimal `Identity.hostHandle` kernel-only accessor
   added to `tls.l` (left as-is — no functional reason to move already-
   working code now that the underlying gap is closed). Mutual TLS remains
   tracked (issue #5930); dotnet server TLS shipped (#5884, D-progress-700).
   **Tls12-floor pinning (issue #5997):** `buildServerSslContext`'s
   `SSLContext.getInstance("TLS")` call for a `Tls12`-floor listener relies
   on this JVM's `jdk.tls.disabledAlgorithms` security property to keep
   TLSv1.0/1.1 disabled — the idiomatic fix (overriding
   `HttpsConfigurator.configure(...)` to call
   `SSLParameters.setProtocols(["TLSv1.2", "TLSv1.3"])` explicitly, mirroring
   the client-side `buildClientSslParameters` pinning) is unreachable for the
   same #5930 class-subclassing reason above. `assertProtocolFloor`
   (`_kernel_jvm/http_server.l`) closes the gap by construction instead: it
   inspects the SAME `getDefaultSSLParameters()` value `HttpsConfigurator`'s
   default `configure()` is about to hand every connection and panics,
   refusing to start the listener, if that set ever includes a protocol
   below TLS 1.2 — a deployment that has weakened
   `jdk.tls.disabledAlgorithms` fails loud at listener construction rather
   than silently downgrading. Applies uniformly to both the non-mTLS
   (`buildServerSslContext`) and mTLS (`buildServerSslContextWithClientCa`)
   context constructors via the shared `buildServerSslContextCore` helper.
   `ServerSslContext.rawContext` (the `SSLContext` the two `serverSslContextFromConfig*` constructors wrap) is
   `@experimental pub` on the JVM so another project can read it (D437; `Std.TcpHost`
   does, and lyric-web's Undertow `serveTls` did until docs/73 S6).
   Verified by `tls_server_jvm_tests.l`: a real handshake proving
   negotiation lands on TLSv1.2 or TLSv1.3, and a client whose own socket is
   pinned to TLSv1.1 alone (`SSLParameters.setProtocols`) failing the
   handshake outright against a `Tls12`-floor listener.
   _Update (D789, docs/73 S4): the `HttpsServer` kernel described here is
   deleted. `startListenerTls` on the JVM is the shared driver over
   `Std.TcpHost`, so mTLS (`requireClientCert`/`clientCa`) works, h2 is offered
   through ALPN, and the `SSLContext` construction and floor check live in
   `_kernel_jvm/tls_server_context.l` (`Std.TlsServerContext`, imported by
   `Std.TcpHost` and `tls_server_jvm_tests.l`, and until docs/73 S6 by
   `lyric-web`'s Undertow kernel; the `pub use` re-export through
   `Std.HttpServer` is gone). The #5930 gap is moot._
6. lyric-web: Undertow `addHttpsListener` + `ENABLE_HTTP2`, `Web.serveTls`,
   `WebTls` config template, typed dotnet `Unsupported` until phase 3;
   docs + book. (After 1; ∥ with 5.) _Shipped in phase 2.2 (issue #5881,
   D-progress-698)_: `Web.serveTls(router, host, port, tls)` on `--target
   jvm` builds an Undertow HTTPS listener via
   `Undertow.Builder.addHttpsListener(port, host, sslContext)` +
   `UndertowOptions.ENABLE_HTTP2` (h2 via ALPN, TLS-only per decision 8),
   reusing the `Std.HttpServer.serverSslContextFromConfig` `SSLContext`
   builder (newly exposed alongside `startListenerTls`) rather than
   re-declaring the `KeyManagerFactory`/`KeyStore`/reflection extern
   boundary. On `--target dotnet` it returns a typed
   `ServerTlsUnsupported` naming phase 3 / issue #5885. A `WebTls` config
   block (declared as a plain `pub config` with required fields — the
   sketch's `pub config … from { }` form isn't valid parser syntax, since
   `from` is the config-derivation keyword) plus `tlsServerConfigFromWebTls`
   give env-overridable cert/key/client-CA paths (D128 decision 2).
   **mTLS shipped on this path** (D-progress-805, issue #6017):
   `Std.HttpServer.serverSslContextFromConfigMtls` (`_kernel_jvm/http_server.l`)
   builds a client-cert `TrustManager` over a trust-only keystore holding
   `TlsServerConfig.clientCa` — the same `java.lang.reflect`-bridged
   `makeTypedArray1` idiom `serverSslContextFromConfig`'s `KeyManager[]`
   already uses, applied to the `TrustManager[]` `SSLContext.init` needs —
   and `Web.Kernel.Runtime.serveTls` wires Undertow's XNIO
   `SSL_CLIENT_AUTH_MODE` socket option (`REQUIRED` when
   `requireClientCert`, `REQUESTED` when `clientCa` is set without it) onto
   the listener via `Undertow.Builder.setSocketOption`. `Web.serveTls`
   (jvm) now only rejects the one genuine misconfiguration —
   `requireClientCert` with no `clientCa` — mirroring the dotnet kernel's
   `InvalidConfig` guard. Verified end-to-end by
   `tests/jvm_server_smoke.l`'s (now `web_smoke.l`'s) in-process HTTPS/h2 self-check (a real
   Undertow TLS listener + a `Std.Http` client that trusts the fixture cert
   and asserts `HttpResponse.negotiatedVersion() == Http2`) plus a
   `curl --http2` cross-check, an mTLS-accept self-check (a client
   presenting a cert signed by the configured `clientCa` connects
   successfully) and an mTLS-reject self-check (an unrelated self-signed
   client cert is rejected at the TLS handshake), and by
   `tests/serve_tls_tests.l` on dotnet.

**Phase 3 — .NET server engine**
7. `_kernel/tcp_host.l`: `TcpListener`/`NetworkStream`/`SslStream` transport
   kernel incl. ALPN + mTLS. ∥ with 8. _Shipped in D-progress-697 (#5882): the
   dotnet `Std.TcpHost` package — `hostListen`/`hostAccept`/`hostConnect`
   (plain), `hostAcceptTls`/`hostUpgradeServerTls` (server-side `SslStream`
   termination from `TlsServerConfig`), `hostRead`/`hostWrite`/`hostClose`
   (`Result[_, TcpError]` byte primitives), and `hostAlpn` (negotiated
   protocol). ALPN advertises `http/1.1` (h2 in phase 4); mTLS is the
   callback-free `ClientCertificateRequired` + `CertificateChainPolicy`
   (`CustomRootTrust`) path — NOT the `RemoteCertificateValidationCallback`
   the §6.1 table originally sketched, which is a custom delegate the FFI
   bridge cannot construct (#5947). Verified by
   `lyric-stdlib/tests/tcp_host_tls_tests.l` (6 cases: plain echo, TLS
   handshake + ALPN + byte round trip against the real Lyric HTTPS client,
   mTLS accept, mTLS reject) in committed dotnet CI. The ALPN
   `List<SslApplicationProtocol>` property is set via a documented reflection
   bridge working around generic-`List<ExternValueType>` FFI gap #6029. Item 9
   (the `Std.HttpServer` server assembly on this kernel) shipped in
   D-progress-700 (#5884)._
8. `Std.HttpEngine` HTTP/1.1: parser, serializer, connection FSM, byte-level
   test corpus. ∥ with 7. _Shipped in D-progress-694 (#5883, PR #5999): the
   protocol engine and its exhaustive (59-case) test corpus, including
   RFC 9112 §3.2 Host-header validation and `EngineLimits.maxBodyBytes`
   enforcement added in the same PR's review round. Its transport (item 7,
   `_kernel/tcp_host.l`, D-progress-697) and server assembly (item 9,
   D-progress-700) have since shipped, so the dotnet server is usable
   end-to-end._
9. Server assembly: `scope`/`spawn` accept loop behind the existing
   `Std.HttpServer` 12-function surface + `startListenerTls`; `HttpListener`
   retired; self-tests. (After 7+8.) _Shipped in D-progress-700 (#5884): the
   dotnet `Std.HttpServer` kernel (`_kernel/http_server.l`) rebuilt on
   `Std.TcpHost` + `Std.HttpEngine`. The `System.Net.HttpListener` externs are
   gone; `HttpContext`/`HttpListener` are now Lyric records and the chunked-
   stream handle is the record `HttpChunkedStream` (was the `System.IO.Stream`
   extern). A background `Task.Run` accept loop spawns one `Task.Run`
   per-connection handler that pumps `hostRead` bytes through its own
   `Std.HttpEngine.Connection`, hands each `RequestComplete` to a
   `ConcurrentQueue`+`SemaphoreSlim` pull queue (`nextContext`), and blocks on a
   per-request `SemaphoreSlim` until the puller's `respond*`/chunked helper
   writes the response. Real OS-thread concurrency (`spawn` is degenerate-
   synchronous on dotnet, D119/D120) fixes the old single-threaded
   `HttpListener.GetContext` loop. `startListenerTls` is real on dotnet via
   `hostAcceptTls` (identity + `minVersion` + ALPN `http/1.1` + callback-free
   mTLS); the phase-2 `NotSupportedOnTarget` stub is gone and the mTLS
   misconfiguration guard returns `Err(InvalidConfig(...))`. The 12-function
   public surface is unchanged, so `lyric-web`/`examples` keep building (only
   the internal `Stream` type name updated to `HttpChunkedStream`). Concurrency
   note: `ConcurrentQueue.TryDequeue(out T)` + `SemaphoreSlim` were chosen over
   `BlockingCollection` because every member has a unique arity (no W0008
   overload ambiguity) and the `out`-parameter dequeue preserves a value-type
   record's reference-typed fields (a generic-return `Take(): T` drops them).
   Verified by `lyric-stdlib/tests/http_server_tests.l` (plaintext GET,
   POST body, keep-alive reuse, concurrent connections, TLS + mTLS accept/reject,
   `startListenerTls` `InvalidConfig` guard) plus curl/real-client interop. Item
   10 (lyric-web onto the new server, #5885) and h2/ALPN end-to-end (#5889)
   remain._
10. lyric-web dotnet onto the new server; `serveTls` end-to-end both
    targets; docs/book/progress sync. (After 9.) _Shipped (D-progress-701,
    #5885): lyric-web's dotnet `serveTls` (`lyric-web/src/web.l`) now calls
    `Std.HttpServer.startListenerTls` and dispatches through the same pull
    loop / `dispatch` core as plaintext `serve`; the phase-2.2 typed
    `ServerTlsUnsupported`-on-dotnet stub is gone. **mTLS is fully supported
    on dotnet** (the config is passed straight through to the callback-free
    mTLS transport kernel); the JVM Undertow listener shipped mTLS too
    (D-progress-805, #6017). A config that cannot bind (mutual-TLS
    misconfiguration or bind failure) returns a typed `ServerTlsUnsupported`
    carrying the underlying
    `TlsListenError` message, never a silent failure. Verified by
    `lyric-web/tests/serve_tls_tests.l` (real in-process `Web.serveTls`
    end-to-end over TLS + mTLS driven by the real Lyric HTTPS client, plus the
    `WebTls` config-template env-var override), wired into CI via `lyric test
    --manifest lyric-web/lyric.toml`; the JVM path stays covered by
    `tests/jvm_server_smoke.l` (since docs/73 S6 `tests/web_smoke.l`, run by
    `scripts/ci/lyric-web-smoke.sh`, on dotnet and the JVM). h2/ALPN end-to-end
    on the dotnet server remains #5889._

**Phase 4 — h2 (engine, .NET first)**
11. HPACK codec + tests. ∥ with 12. _Shipped (D-progress-695, #5886):
    `Std.HttpEngine.Hpack` (`lyric-stdlib/std/http_hpack.l`) — a complete,
    pure-Lyric HPACK (RFC 7541) codec: static table (Appendix A, 61 entries),
    dynamic table with `len(name)+len(value)+32` cost accounting, FIFO
    eviction, the oversized-entry-empties-the-table rule, and
    `SETTINGS_HEADER_TABLE_SIZE`-bounded size updates; integer (§5.1) and
    string (§5.2) primitives; the full Appendix B Huffman code (encode +
    trie decode with EOS/padding conformance rejection); and all §6
    representations (indexed, the three literal forms, and size update). No
    externs, no kernel file. `http_hpack_tests.l` (39 cases) asserts the
    codec byte-for-byte against **every RFC 7541 Appendix C vector**
    (C.1–C.6, incl. the C.5/C.6 eviction sequences at table size 256) in both
    directions plus round-trip and adversarial (integer/table-size bombs,
    embedded EOS, invalid Huffman padding) cases; all pass identically on
    `--target dotnet` and `--target jvm`, wired into CI beside
    `http_engine_tests.l`. Encoder policy boundary: always-Huffman-or-never
    (deterministic, RFC-vector-reproducing); size-optimal per-literal choice
    is a tracked follow-up, not a correctness gap._
12. h2 frame codec + tests. ∥ with 11. _Shipped (D-progress-696, #5887):
    `Std.HttpEngine.H2Frame` — pure-Lyric, no-extern frame codec covering the
    9-octet header (§4.1) and all ten §6 frame types (DATA, HEADERS, PRIORITY
    parsed-but-deprecated, RST_STREAM, SETTINGS, PUSH_PROMISE, PING, GOAWAY,
    WINDOW_UPDATE, CONTINUATION) + `UnknownFrame` pass-through, flags/padding,
    the §3.4 connection preface, `SETTINGS_MAX_FRAME_SIZE` (§4.2) enforcement,
    and a sans-IO streaming `FrameDecoder` with typed `FrameError` connection-
    vs stream-level signalling. 58-case byte-vector `@test_module` green on
    dotnet + jvm. HPACK (#5886) and the connection/stream FSM + flow control
    (#5888) stay out of scope — fragments are opaque `slice[Byte]`._
13. h2 connection/stream FSM + flow control + SETTINGS/GOAWAY. (After 11+12.)
    _Shipped (D-progress-699, #5888): `Std.HttpEngine.H2Conn`
    (`lyric-stdlib/std/http_h2conn.l`) — a pure-Lyric, no-extern, sans-IO
    **server-side** HTTP/2 connection/stream state machine composing the frame
    codec (#5887) and HPACK (#5886). Covers the §3.4 preface + `SETTINGS`
    handshake (auto-ACK); `SETTINGS` validation/application incl. the
    `INITIAL_WINDOW_SIZE`-change window adjustment (§6.9.2); the §5.1 per-stream
    lifecycle (idle → open → half-closed remote/local → closed) with
    illegal-transition rejection; HEADERS + CONTINUATION reassembly (§6.2/§6.10)
    feeding the HPACK decoder (incl. the §4.3 decode-a-refused-stream rule);
    connection- and per-stream flow control (§6.9) on both the receive side
    (overrun → `FLOW_CONTROL_ERROR`) and the send side (`sendData` bounded by
    the peer window; `WINDOW_UPDATE` replenish); the concurrent-streams limit
    (`REFUSED_STREAM`); `PING` auto-ACK; `GOAWAY` (received + `sendGoAway`); and
    the §5.4 connection-vs-stream error classification (`GOAWAY` vs
    `RST_STREAM`). No server push (`PUSH_PROMISE` → `PROTOCOL_ERROR`); no
    priority tree (`PRIORITY` accepted + ignored). 70-case `@test_module`
    (`http_h2conn_tests.l`) drives the FSM end to end through the real
    `H2Frame` + `Hpack` calls, green on dotnet + jvm and wired into CI beside
    the #5886/#5887 steps. One remaining tracked bounded characteristic
    (#6063 padded-DATA receive-accounting); #6064 (closed-stream pruning)
    shipped via D-progress-631._
14. ALPN wiring in the dotnet transport + e2e h2 self-test (own client +
    `curl --http2`). (After 13.) _Shipped (D-progress-704, #5889):
    `Std.TcpHost` advertises `h2` ahead of `http/1.1` via ALPN, and the dotnet
    `Std.HttpServer` selects the protocol on `hostAlpn` — `"h2"` drives the
    pure-Lyric `Std.HttpEngine.H2Conn` FSM (#5888), else HTTP/1.1. An h2 request
    stream is dispatched as an ordinary `HttpContext` onto the same pull queue,
    and its response is HPACK-encoded + framed as flow-controlled DATA back
    through the H2Conn send path, so `lyric-web`/`examples` serve h2 with no
    source change. Race-free by construction: all socket I/O and h2 FSM mutation
    stay on the connection task; the puller only fills a per-stream response
    mailbox. Verified by `http_server_tests.l` (GET + POST + multiplexed
    streams, each asserting `HttpResponse.negotiatedVersion() == Http2`) — our
    own .NET-backed HTTPS client and the pure-Lyric h2 server verifying each
    other — plus a `curl --http2` CI smoke (`h2_smoke.l`) as the
    independent nghttp2 cross-check (`%{http_version}` 2, `%{http_code}` 200).
    The v1 bounded characteristics (per-connection stream serialization; response
    body bounded by the peer's granted flow-control window; buffered h2 chunked
    responses) were removed by the send scheduler (D296, #6107), verified by
    `http_server_tests.l` (slow handler vs fast stream, concurrent large
    bodies, 3.2 MB chunked backpressure) and the curl scheduler smoke
    (`scripts/ci/h2-scheduler-smoke.sh`: concurrency, incremental chunks,
    reset abort). TLS-only per decision 7._

**Phase 5 — native (opens when native HTTP work starts)**
15. `lyric_tls_*` OpenSSL seam in `lyric-rt` + socket transport + client;
    server thread-per-connection; banded like N-items in `docs/native-plan/`
    (Phase N9). _Banded and started (D-progress-703, #5890): the C foundation
    **N9.1 — the `lyric_sock_*` + `lyric_tls_*` seam — shipped**. It is a
    blocking POSIX socket transport plus a TLS seam over OpenSSL 3.x loaded
    DYNAMICALLY (dlopen/dlsym on first use — `lyric_rt.a` carries no link-time
    libssl/libcrypto dependency, so a non-TLS binary never loads OpenSSL and
    the seam can be re-pointed at mbedTLS by swapping `src/lyric_tls.c` alone,
    the §7 decision-10 intent). Covers context create/free (client + server),
    PEM cert/key load, client connect + handshake (SNI + hostname verification
    hard-wired on, §4 dual-key insecure override), server accept + handshake,
    read/write/shutdown, ALPN advertise/select on both roles, and mTLS
    (client-CA verify + require-client-cert), with a thread-local
    `lyric_tls_last_error` diagnostic seam. Verified by
    `lyric-rt/test/lyric_tls_test.c` — real loopback handshakes with an
    embedded EC test PKI (plain round-trip, server-auth + ALPN, TLS 1.3 floor,
    mTLS accept, mTLS reject, hostname-mismatch rejection, insecure-skip-verify)
    — run in CI under clang + gcc (`make -C lyric-rt test`) plus a gcc ASan run
    (`make -C lyric-rt test-asan`). The Lyric-level layers are follow-on
    N-items, each gated on a stdlib native port. **N9.2 — `Std.TcpHost`
    native twin — shipped (D-progress-712, #6103)**: `_kernel_native/
    tcp_host.l` (the seam `extern func`s, `hostListen`/`hostConnect`/
    `hostStopListener`/`hostAccept`/`hostAcceptTls`/`hostUpgradeServerTls`/
    `hostAlpn`/`hostRead`/`hostWrite`/`hostClose`; this is the ship-time
    enumeration — see the N9.3 addendum below for `hostCloseListener`,
    added later and REQUIRED alongside `hostStopListener` for the
    #6883 TOCTOU fix, not a one-call replacement for it) plus its two gating
    prerequisites, `_kernel_native/encoding_host.l` (`Std.Encoding`, porting
    the JVM twin's pure-Lyric accumulator — native's `lyric_rt` list kernel
    is genuinely byte-typed, so the .NET twin's `List<object>`-erasure
    workaround doesn't apply) and `_kernel_native/tls_host.l` (`Std.TlsHost`,
    whose native `CertHandle` holds PEM text directly rather than a parsed
    OpenSSL object — the seam has no standalone parse-only function, only
    PEM-text-taking context constructors — with three new seam functions,
    `lyric_tls_validate_cert_pem`/`_key_pem`/`_identity_pem`, added for eager
    load-time validation matching the dotnet/JVM twins' contract).
    `Listener`/`Conn` are plain records (not `opaque type` — `opaque type`
    itself compiles, constructs, and releases fine on native (#6234 part 1,
    D-progress-713); the reason is that no custom-destructor hook exists yet
    for ARC to run cleanup on a raw resource field, #6234 part 2, still
    open) with the TLS connection handle represented as a `Long` rather than
    `NativePtr[Byte]` (the mode checker's N0100 boundary rejects a raw
    pointer stored in a heap-type field; a pointer and an `i64` are the same
    machine word on every native-target triple). Verified by
    `lyric-compiler/lyric/llvm_tls_self_test.l`, wired into the
    `native-backend-self-tests` CI job, all ASan-compiled: `Std.Encoding`
    round-trip (incl. a supplementary-plane codepoint); `Std.Tls` PEM
    loading incl. malformed-key rejection through `Std.Tls`'s real public
    API (`Certificate.fromPem`/`Identity.fromPem`), now that #6234 part 1
    (§7 item 4 above) unblocks it, with the file's original kernel-boundary variant
    (`Std.TlsHost` called directly) kept alongside for defense in depth;
    and a plain `Std.TcpHost` round-trip; a real loopback TLS handshake via
    `hostAcceptTls` (server side, against a client on a genuine second
    pthread driving the raw `lyric_tls_client_*` seam directly — client TLS
    itself stays out of scope here, deferred to N9.4/#6105) has since
    shipped too (D-progress-807 in `docs/03-decision-log.md`), which also
    fixed two previously-latent `Lyric.LlvmCodegen`/`Lyric.LlvmBridge`
    UFCS-resolution bugs the new case surfaced. **N9.4 — `Std.Http` native client twin — shipped
    (D-progress-823, #6105)**: `_kernel_native/http_host.l`, matching the
    dotnet/JVM twins' public surface (`hostDefaultClient`/
    `hostClientWithTls`/`hostMakeRequest`/`hostSendSafe`/`hostGetSafe`/
    `hostPostStringSafe`/`hostReadBodyTextSafe`/…), plus a client-TLS
    extension to `_kernel_native/tcp_host.l` (`hostConnectTls`/
    `hostUpgradeClientTls`, a `TlsClientTrust` union covering system-default/
    additive-CA/exclusive-CA/insecure trust) and a new
    `lyric_tls_client_new_additive` seam function in `lyric-rt` (loads the
    system trust store AND a caller-supplied CA, needed because the
    existing `lyric_tls_client_new` treats a non-empty CA as exclusive —
    docs/61 §3.2's `withCaCertificate` needs additive semantics). SNI and
    hostname verification are hard-wired on (inherited from the N9.1 seam);
    the dual-key insecure policy (§4) is reused as-is. Two plan corrections
    surfaced during implementation, both cited in D-progress-823 with exact
    repro text: (1) `Std.HttpEngine` — the plan's intended reuse target for
    a client wire-protocol state machine — is server-only, so the client
    speaks a hand-rolled HTTP/1.1 wire protocol instead (request/status line,
    header parsing, `Content-Length`/chunked framing per RFC 9112, and a
    301/302/303/307/308 redirect loop), all built from `String`/byte
    primitives alone, since no sans-IO client engine exists anywhere in the
    tree to reuse; (2) `Std.Http.HttpClient`'s own interface surface cannot
    be constructed on native today — its seven methods are all `async func`,
    and `Lyric.LlvmCodegen`'s interface vtable dispatch (N3.2) only lowers
    non-generic, non-async abstract methods, confirmed with both the real
    `HttpClient` interface and an isolated same-shape repro. This is a
    pre-existing, general compiler gap (not specific to this kernel or to
    HTTP), so `_kernel_native/http_host.l` is the real, substantive
    deliverable and is called directly rather than through `Std.Http`'s
    builder surface; `Std.Http`'s own free functions
    (`getAsync`/`postAsync`/`sendAsync`) already route into this same kernel
    and will work unmodified once the interface-dispatch gap closes
    separately. Verified by `lyric-compiler/lyric/llvm_http_client_self_test.l`
    (wired into `native-backend-self-tests`, ASan-compiled): a real loopback
    HTTPS round trip — TLS handshake against a self-signed certificate
    pinned via exclusive-CA trust (real chain + hostname verification, not
    `withInsecureSkipVerify`), a 302 redirect followed to a fresh TLS
    connection (this kernel never keeps a connection alive — always
    `Connection: close`), and a chunked-transfer-encoding response body
    dechunked back to the original text — with the server driving
    `Std.TcpHost.hostAcceptTls`/`hostRead`/`hostWrite` directly on a second
    pthread (a TLS handshake needs both peers actively driving I/O at once,
    unlike a bare TCP `connect`). **N9.3 — `Std.HttpServer` native twin —
    shipped** (D-progress-850, #6104): `_kernel_native/http_server.l`, the
    same twelve-function surface + `startListenerTls` as the dotnet/JVM
    twins, following the dotnet twin's architecture (drive
    `Std.HttpEngine`'s per-connection FSM over `Std.TcpHost`) rather than
    the JVM twin's (bypass the engine via the JDK's own `HttpServer`).
    Thread-per-connection over real `pthread_create`d OS threads (native
    `spawn`/`scope` is a single-threaded coroutine scheduler, not genuine
    concurrency), with the pull-model hand-off queue built directly from
    `lyric_mutex_*`/`lyric_sem_*` (D-progress-809) since there is no BCL
    `ConcurrentQueue`/`SemaphoreSlim` equivalent. `stopListener`
    deterministically `pthread_join`s the accept thread and every spawned
    connection thread before freeing the queue's buffers — a stronger,
    blocking-until-drained shutdown contract than the dotnet/JVM twins'
    fire-and-forget one, needed because native has no GC to defer the
    cleanup to. HTTP/1.1 only in this v1 (no h2 codepath): since
    `_kernel_native/tcp_host.l`'s TLS accept unconditionally advertises `h2`
    ahead of `http/1.1`, a connection that actually negotiates `h2` is
    closed immediately rather than fed to the HTTP/1.1 parser — native
    ALPN-selected h2 is N9.5's job. No `LYRIC_HTTP_MAX_CONNECTIONS`
    backpressure cap yet (`Std.Parse`, needed to read the override, has no
    `_kernel_native/` twin). Verified by
    `lyric-compiler/lyric/llvm_http_server_self_test.l` (ten cases: a
    plaintext round trip, a real concurrent TLS round trip via N9.4's
    `hostConnectTls` on a second pthread, the h2-rejection guard, a
    keep-alive round trip over one connection, the #6791 regression
    — `stopListener` must not hang on a genuinely idle keep-alive
    connection, fixed by tracking every accepted `Conn` and
    `hostShutdown`-ing each one before joining its handler thread — the
    #6792 regression — `spawnHandler` must register a connection
    into the active-connection registry BEFORE spawning its handler
    thread, not after, or a connection that finishes fast enough (a
    connect-then-immediate-disconnect scan) can race its own
    unregistration and leave a stale, already-closed entry behind — the
    #6795 regression — `stopListener` must hold the queue mutex
    across its ENTIRE snapshot-then-`hostShutdown` sequence, not just
    the snapshot, or a connection finishing naturally and concurrently
    (an ordinary `Connection: close` exchange completing while
    `stopListener` runs) can be unregistered and closed by its own
    thread in between, so `hostShutdown` ends up acting on an
    already-closed, potentially fd-reused descriptor — the #6802
    regression — `stopListener` must not free the queue's mutex/
    semaphore while a caller-owned puller thread is genuinely parked in
    `nextContext`, or that thread's own blocking wait use-after-frees
    them (fixed by a `waitingPullers` counter plus a LeakSanitizer-
    ignore for the disclosed retention that results) — and the #6803
    regression — `enqueueContext` must post its availability credit
    before releasing the queue mutex, not after, or a handler thread
    preempted in between can have its already-queued context orphaned
    by `stopListener`'s abandoned-queue drain — and the #6806 regression
    — `stopListener` must wake an accept-loop thread that never accepted a
    single connection using a purely portable mechanism (a self-pipe
    multiplexed with the listening socket via `poll(2)`, replacing a
    `shutdown()` call on the listening socket whose "unblock a concurrent
    `accept()`" side effect is Linux-only — see #6804/#6806 and
    `_kernel_native/tcp_host.l`'s `hostStopListener`/`hostAccept` doc
    comments — and confirmed on Linux CI to still wake the accept loop
    with no live connection ever having existed, across ten repeated
    listener start/stop cycles). A follow-up review of this same fix
    (#6883) found a TOCTOU fd-reuse race in closing the wake-pipe/
    listening-socket fds immediately on signal rather than after the
    accept thread's confirmed exit — fixed by splitting
    `hostStopListener` (signal only) from a new `hostCloseListener`
    (release only, called only after `pthreadJoin` on the accept
    thread), per D-progress-908's addendum in `docs/decisions/`.
    **N9.5** lyric-web `serveTls` + ALPN h2 investigated and found ⛔
    BLOCKED on two independent structural gaps, neither a lyric-web nor an
    accept-loop wiring fix (D-progress-852): the h2 FSM is not actually
    target-independent (`Std.HttpEngine.H2Conn`/`H2Frame`/`Hpack` use 49
    `inout` parameters, and native `inout`/`out` lowering does not exist —
    issue #6808, depends on #6794), and the native build pipeline has no
    project/multi-package support at all, so no ecosystem library
    (`lyric-web` included) can be imported into a native build today —
    issue #6809. See `docs/native-plan/08-work-items.md` Phase N9 for the full
    banding and prerequisites.
    **N9.6 (D-progress-853, #6794)** ✅ SHIPPED: general native `out`/
    `inout` function-parameter lowering. Unblocks `Std.HttpEngine.H2Frame`'s
    entire `inout` dispatch chain (verified compiling and running standalone
    on `--target native`), but does NOT fully unblock N9.5's h2 half —
    `Std.HttpEngine.Hpack`'s Huffman codec calls `Std.Char`, which has no
    native kernel (`_kernel_native/char_host.l` twin), a separate,
    newly-filed gap (issue #6811). N9.5 stays blocked on issue #6809
    (project/multi-package support) and #6811 (Std.Char native kernel)._
    **N9.12 (D-progress-899, #6811)** ✅ SHIPPED: the `Std.Char` native
    kernel twin (ASCII-range classification/case conversion, a zero-cost
    code-point bridge; full non-ASCII Unicode classification deferred as a
    tracked gap, issue #6858). Verifying it against Hpack's real Huffman
    codec surfaced and fixed two more, previously-undiscovered native
    codegen gaps, neither Hpack-specific: `List`/`Map` indexed-assignment
    (`xs[i] = e`) had no native lowering at all (`Hpack.buildHuffTrie`'s
    `List[Int]` mutation), and `?` silently failed to desugar for any
    `Std.*` stdlib function reached across a package boundary from a
    native build's entry file (generalizing the narrower symptom
    `_kernel_native/http_host.l` already worked around by hand,
    D-progress-823) — worked around the same way in `Std.HttpEngine.Hpack`
    (14 sites rewritten to explicit `match`/early-return), verified
    behavior-preserving on dotnet/JVM via the existing 39/39 + 73/73 test
    suites. **Result: the full HPACK decode path AND the complete
    `Std.HttpEngine.H2Conn.feed()` FSM (all 38 `inout H2Connection` sites)
    now compile and run correctly on `--target native`, byte-for-byte
    matching dotnet** — verified via `feed()` decoding a real client
    preface + SETTINGS + HEADERS byte stream to the expected
    `H2RequestHeaders` event. HPACK's *encode* path
    (`encodeHeaderList`/`stringToOctets`) remains blocked on the
    pre-existing, separately-owned **issue #6237** (`String` bracket
    indexing, `group:native-string-runtime`) — #6808 stays open, re-scoped
    to exactly that one remaining blocker.

Every PR carries its own docs/book/progress-log sync per the working
conventions; none lands with a silent one-target gap.

## 9. Open questions

- **Q-TLS-001** — macOS native trust: bundled CA file vs Security.framework
  bridge. (Phase 5.)
- **Q-TLS-002** — .NET client HTTP/3 opt-in: msquic distribution/detection
  story and whether `Http3` means exact or 3-or-lower. (Post-phase-4.)
- **Q-TLS-003** — certificate reload/rotation for long-running servers
  (ACME renewals): v1 requires a restart; is a `reloadTls()` or
  mtime-watch surface warranted, and on which layer?
- **Q-TLS-004** — session resumption and 0-RTT policy on native (0-RTT off
  by default; is resumption cache size/TTL configurable?).
- **Q-TLS-005** — JVM engine-convergence bar: what load-test harness and
  threshold constitutes "performance evidence" for §6.5(c)?
- **Q-TLS-006** — PKCS#12 import in `Std.Tls` for Windows-centric consumers:
  needed, or does PEM-only hold? The compiler-level blocker this previously
  implied (`X509CertificateLoader.LoadPkcs12`'s `X509KeyStorageFlags`
  parameter needs bitwise-composable extern enum values, which Lyric could
  not express) is resolved and verified — see docs/42 §5's 2026-09 status
  update and `lyric-compiler/lyric/extern_enum_flags_self_test.l`. Whether
  to actually wire PKCS#12 loading into `Std.Tls` remains open; nothing
  about it is blocked on the compiler anymore.

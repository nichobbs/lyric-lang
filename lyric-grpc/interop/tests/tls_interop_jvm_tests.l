//! tests/tls_interop_jvm_tests.l — gRPC over TLS between lyric-grpc and grpc-java,
//! both directions (#9404).
//!
//! The plain-text interop suites check the framing against a mature peer; this
//! one checks the TLS layer the same way: the handshake with ALPN `h2`, CA
//! pinning, hostname verification, mutual TLS and the failure to connect, with
//! grpc-java's Netty (BoringSSL) as the independent implementation.
//!
//!   grpc-java client -> `Grpc.Server` (`Grpc.startHandleTlsAt`)
//!   `Grpc.Client` (`Grpc.openChannelWith`) -> grpc-java server
//!
//! Methods of service `test.Echo`: `Echo` (unary), `Fail` (NOT_FOUND "nothing
//! here"), `Count` (server streaming, request byte n -> messages [0]..[n-1]).
//! Declaring `extern`s here is the documented test-only exception to the
//! `_kernel/`-only extern rule for driving the opposite side of a real protocol.
@cfg(target = "jvm")
@test_module
package Grpc.TlsInteropJvmTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Testing
import Std.Tls
import Grpc
import Grpc.Types
import Grpc.Interop.Jvm
import Grpc.Interop.TlsFixtures

extern type JServer = "io.grpc.Server"

extern type JNettyServerBuilder = "io.grpc.netty.shaded.io.grpc.netty.NettyServerBuilder"

extern type JClientAuth = "io.grpc.netty.shaded.io.netty.handler.ssl.ClientAuth"

extern type JServerServiceDefinition = "io.grpc.ServerServiceDefinition"

extern type JServiceBuilder = "io.grpc.ServerServiceDefinition$Builder"

extern type JServerCallHandler = "io.grpc.ServerCallHandler"

extern type JUnaryMethod = "io.grpc.stub.ServerCalls$UnaryMethod"

extern type JServerStreamingMethod = "io.grpc.stub.ServerCalls$ServerStreamingMethod"

extern type JStreamObserver = "io.grpc.stub.StreamObserver"

extern type JStatus = "io.grpc.Status"

// ─── Pass-through marshaller (message type = the serialized stream) ──────────
func bytesToStream(bytes: in slice[Byte]): JInputStream {
  JByteArrayInputStream.new(bytes)
}

func streamToBytes(stream: in JInputStream): slice[Byte] {
  stream.readAllBytes()
}

func drainToStream(stream: in JInputStream): JInputStream {
  JByteArrayInputStream.new(stream.readAllBytes())
}

record StreamMarshaller {
  tag: Int
}

impl JMarshaller for StreamMarshaller {
  func stream(value: in JInputStream): JInputStream {
    value
  }

  func parse(stream: in JInputStream): JInputStream {
    drainToStream(stream)
  }
}

@externStatic
@externTarget("io.grpc.MethodDescriptor.newBuilder")
func methodDescriptorBuilder(req: in JMarshaller, resp: in JMarshaller): JMethodDescriptorBuilder = ()

func buildMethod(method: in String, kind: in JMethodType): JMethodDescriptor {
  val marshaller: JMarshaller = StreamMarshaller(tag = 0)
  val b = methodDescriptorBuilder(marshaller, marshaller)
  val _ = b.setType(kind)
  val _ = b.setFullMethodName(JMethodDescriptor.generateFullMethodName("test.Echo", method))
  b.build()
}

// ─── grpc-java handlers ──────────────────────────────────────────────────────
record JavaEchoHandler {
  tag: Int
}

impl JUnaryMethod for JavaEchoHandler {
  func invoke(request: in JInputStream, observer: in JStreamObserver): Unit {
    observer.onNext(bytesToStream(streamToBytes(request)))
    observer.onCompleted()
  }
}

record JavaFailHandler {
  tag: Int
}

impl JUnaryMethod for JavaFailHandler {
  func invoke(request: in JInputStream, observer: in JStreamObserver): Unit {
    observer.onError(JStatus.NOT_FOUND.withDescription("nothing here").asRuntimeException())
  }
}

func countMessages(request: in JInputStream, observer: in JStreamObserver): Unit {
  val n = streamToBytes(request)[0].toInt()
  var i = 0
  while i < n {
    val one: slice[Byte] = [i.toByte()]
    observer.onNext(bytesToStream(one))
    i = i + 1
  }
  observer.onCompleted()
}

record JavaCountHandler {
  tag: Int
}

impl JServerStreamingMethod for JavaCountHandler {
  func invoke(request: in JInputStream, observer: in JStreamObserver): Unit {
    countMessages(request, observer)
  }
}

@externStatic
@externTarget("io.grpc.stub.ServerCalls.asyncUnaryCall")
func unaryHandler(m: in JUnaryMethod): JServerCallHandler = ()

@externStatic
@externTarget("io.grpc.stub.ServerCalls.asyncServerStreamingCall")
func streamingHandler(m: in JServerStreamingMethod): JServerCallHandler = ()

func buildService(): JServerServiceDefinition {
  val b = JServerServiceDefinition.builder("test.Echo")
  val echo: JUnaryMethod = JavaEchoHandler(tag = 0)
  val fail: JUnaryMethod = JavaFailHandler(tag = 0)
  val count: JServerStreamingMethod = JavaCountHandler(tag = 0)
  val _ = b.addMethod(buildMethod("Echo", JMethodType.UNARY), unaryHandler(echo))
  val _ = b.addMethod(buildMethod("Fail", JMethodType.UNARY), unaryHandler(fail))
  val _ = b.addMethod(buildMethod("Count", JMethodType.SERVER_STREAMING), streamingHandler(count))
  b.build()
}

func pemStream(pem: in String): JInputStream {
  JByteArrayInputStream.new(encodeUtf8(pem))
}

/// A grpc-java TLS server on an ephemeral port. `requireClientCert` makes it a
/// mutual-TLS server that trusts clients signed by the test CA.
func startJavaTlsServer(requireClientCert: in Bool): JServer {
  val ssl: JSslContextBuilder = JGrpcSslContexts.forServer(pemStream(serverCertPem), pemStream(serverKeyPem))
  if requireClientCert {
    val _ = ssl.trustManager(pemStream(caCertPem))
    val _ = ssl.clientAuth(JClientAuth.REQUIRE)
  }
  val sslContext: JSslContext = ssl.build()
  val builder = JNettyServerBuilder.forPort(0)
  val _ = builder.sslContext(sslContext)
  val _ = builder.addService(buildService())
  val server = builder.build()
  val _ = server.start()
  server
}

func stopJavaServer(server: in JServer): Unit {
  val _ = server.shutdownNow()
}

// ─── The pure-Lyric server ───────────────────────────────────────────────────
func bytesOf(xs: in List[Int]): slice[Byte] {
  val acc: List[Byte] = newList()
  for x in xs {
    acc.add(x.toByte())
  }
  acc.toArray()
}

func repeated(n: in Int): slice[Byte] {
  val acc: List[Byte] = newListWithCapacity(n)
  var i = 0
  while i < n {
    acc.add((i % 251).toByte())
    i = i + 1
  }
  acc.toArray()
}

func echo(req: in slice[Byte], meta: in slice[GrpcMetadataEntry]): Result[slice[Byte], GrpcStatus] {
  Std.Core.Ok(req)
}

func fail(req: in slice[Byte], meta: in slice[GrpcMetadataEntry]): Result[slice[Byte], GrpcStatus] {
  Std.Core.Err(Grpc.notFound("nothing here"))
}

func count(
  req: in slice[Byte], meta: in slice[GrpcMetadataEntry], emit: in (slice[Byte]) -> Bool
): Result[Unit, GrpcStatus] {
  val n = req[0].toInt()
  var i = 0
  while i < n {
    if not emit(bytesOf([i])) {
      return Std.Core.Ok(())
    }
    i = i + 1
  }
  Std.Core.Ok(())
}

func serverIdentity(): Identity {
  match Identity.fromPem(serverCertPem, serverKeyPem) {
    case Std.Core.Ok(i) -> i
    case Std.Core.Err(e) -> panic("server identity: " + TlsError.message(e))
  }
}

func serverTlsConfig(requireClientCert: in Bool): TlsServerConfig {
  if requireClientCert {
    val ca = match Certificate.fromPem(caCertPem) {
      case Std.Core.Ok(c) -> c
      case Std.Core.Err(e) -> panic("test CA: " + TlsError.message(e))
    }
    TlsServerConfig(identity = serverIdentity(), clientCa = Some(value = ca), requireClientCert = true)
  } else {
    TlsServerConfig(identity = serverIdentity())
  }
}

func startLyricTlsServer(requireClientCert: in Bool): GrpcServerHandle {
  var r = Grpc.create()
  r = Grpc.addUnary(r, "test.Echo", "Echo", echo)
  r = Grpc.addUnary(r, "test.Echo", "Fail", fail)
  r = Grpc.addServerStreaming(r, "test.Echo", "Count", count)
  Grpc.startHandleTlsAt(r, "127.0.0.1", 0, serverTlsConfig(requireClientCert))
}

func code(st: in GrpcStatus): Int {
  statusCodeToInt(st.code)
}

// ─── grpc-java client -> Grpc.Server ─────────────────────────────────────────
func openJavaTls(server: in GrpcServerHandle, caPem: in String, certPem: in String, keyPem: in String): Int {
  val address = "https://127.0.0.1:" + Grpc.serverPort(server).toString()
  match Grpc.Interop.Jvm.netOpenChannelTls(address, caPem, certPem, keyPem) {
    case Std.Core.Ok(ch) -> ch
    case Std.Core.Err(m) -> panic("netOpenChannelTls failed: " + m)
  }
}

func javaUnary(ch: in Int, method: in String, payload: in slice[Byte]): Result[slice[Byte], GrpcStatus] {
  Grpc.Interop.Jvm.netCallUnary(ch, "test.Echo", method, payload, 10000, "")
}

test "tls: a grpc-java client that pins the CA reaches Grpc.Server over ALPN h2: unary, large message, server stream, error status" {
  val server = startLyricTlsServer(false)
  val ch = openJavaTls(server, caCertPem, "", "")
  match javaUnary(ch, "Echo", bytesOf([1, 2, 3])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 3, "small")
    case Std.Core.Err(st) -> assertTrue(false, "small: " + st.message)
  }
  val big = repeated(1500000)
  match javaUnary(ch, "Echo", big) {
    case Std.Core.Ok(r) -> {
      assertEqualInt(r.length, 1500000, "1.5 MB")
      assertEqualInt(r[1499999].toInt(), big[1499999].toInt(), "intact")
    }
    case Std.Core.Err(st) -> assertTrue(false, "big: " + st.message)
  }
  match javaUnary(ch, "Fail", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "expected NOT_FOUND")
    case Std.Core.Err(st) -> {
      assertEqualInt(code(st), 5, "NOT_FOUND")
      assertTrue(st.message.contains("nothing here"), "message: " + st.message)
    }
  }
  match Grpc.Interop.Jvm.netOpenServerStream(ch, "test.Echo", "Count", bytesOf([4]), 10000, "") {
    case Std.Core.Err(st) -> assertTrue(false, "open: " + st.message)
    case Std.Core.Ok(stream) -> {
      var seen = 0
      var running = true
      while running {
        match Grpc.Interop.Jvm.netNextStreamMessage(stream) {
          case Std.Core.Ok(Some(m)) -> {
            assertEqualInt(m[0].toInt(), seen, "message " + seen.toString())
            seen = seen + 1
          }
          case Std.Core.Ok(None) -> {
            running = false
          }
          case Std.Core.Err(st) -> {
            assertTrue(false, "stream: " + st.message)
            running = false
          }
        }
      }
      assertEqualInt(seen, 4, "four messages")
      Grpc.Interop.Jvm.netCloseStream(stream)
    }
  }
  Grpc.Interop.Jvm.netCloseChannel(ch)
  Grpc.stop(server, 1000)
}

test "tls: a grpc-java client that does not trust the server certificate is UNAVAILABLE" {
  val server = startLyricTlsServer(false)
  val ch = openJavaTls(server, "", "", "")
  match javaUnary(ch, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "the test CA is not in the JDK trust store")
    case Std.Core.Err(st) -> assertEqualInt(code(st), 14, "UNAVAILABLE")
  }
  Grpc.Interop.Jvm.netCloseChannel(ch)
  Grpc.stop(server, 1000)
}

test "tls: a grpc-java client with a client identity reaches a mutual-TLS Grpc.Server, and one without is UNAVAILABLE" {
  val server = startLyricTlsServer(true)
  val withId = openJavaTls(server, caCertPem, clientCertPem, clientKeyPem)
  match javaUnary(withId, "Echo", bytesOf([6, 7])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 2, "echoed over mutual TLS")
    case Std.Core.Err(st) -> assertTrue(false, "mTLS: " + st.message)
  }
  Grpc.Interop.Jvm.netCloseChannel(withId)
  val without = openJavaTls(server, caCertPem, "", "")
  match javaUnary(without, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(
      false,
      "a server that requires a client certificate must refuse a client without one"
    )
    case Std.Core.Err(st) -> assertEqualInt(code(st), 14, "UNAVAILABLE")
  }
  Grpc.Interop.Jvm.netCloseChannel(without)
  Grpc.stop(server, 1000)
}

// ─── Grpc.Client -> grpc-java server ─────────────────────────────────────────
func openLyric(server: in JServer, o: in ChannelOptions): GrpcChannel {
  match Grpc.openChannelWith("https://127.0.0.1:" + server.getPort().toString(), o) {
    case Std.Core.Ok(ch) -> ch
    case Std.Core.Err(m) -> panic("openChannelWith failed: " + m)
  }
}

func pinned(): ChannelOptions {
  val o = Grpc.defaultChannelOptions()
  o.trust = TlsTrustExclusive(caPem = caCertPem)
  o
}

func clientIdentity(): Identity {
  match Identity.fromPem(clientCertPem, clientKeyPem) {
    case Std.Core.Ok(i) -> i
    case Std.Core.Err(e) -> panic("client identity: " + TlsError.message(e))
  }
}

func lyricUnary(ch: in GrpcChannel, method: in String, payload: in slice[Byte]): Result[slice[Byte], GrpcStatus] {
  Grpc.callUnary(ch, "test.Echo", method, payload, Grpc.withTimeout(Grpc.defaultOptions(), 10000))
}

test "tls: Grpc.Client that pins the CA reaches a grpc-java TLS server over ALPN h2: unary, large message, server stream, error status" {
  val server = startJavaTlsServer(false)
  val ch = openLyric(server, pinned())
  match lyricUnary(ch, "Echo", bytesOf([1, 2, 3])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 3, "small")
    case Std.Core.Err(st) -> assertTrue(false, "small: " + st.message)
  }
  val big = repeated(1500000)
  match lyricUnary(ch, "Echo", big) {
    case Std.Core.Ok(r) -> {
      assertEqualInt(r.length, 1500000, "1.5 MB")
      assertEqualInt(r[1499999].toInt(), big[1499999].toInt(), "intact")
    }
    case Std.Core.Err(st) -> assertTrue(false, "big: " + st.message)
  }
  match lyricUnary(ch, "Fail", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "expected NOT_FOUND")
    case Std.Core.Err(st) -> {
      assertEqualInt(code(st), 5, "NOT_FOUND")
      assertEqual(st.message, "nothing here", "message")
    }
  }
  match Grpc.openServerStream(ch, "test.Echo", "Count", bytesOf([3]), Grpc.withTimeout(Grpc.defaultOptions(), 10000)) {
    case Std.Core.Err(st) -> assertTrue(false, "open: " + st.message)
    case Std.Core.Ok(stream) -> {
      var seen = 0
      var running = true
      while running {
        match Grpc.nextMessage(stream) {
          case Std.Core.Ok(Some(m)) -> {
            assertEqualInt(m[0].toInt(), seen, "message " + seen.toString())
            seen = seen + 1
          }
          case Std.Core.Ok(None) -> {
            running = false
          }
          case Std.Core.Err(st) -> {
            assertTrue(false, "stream: " + st.message)
            running = false
          }
        }
      }
      assertEqualInt(seen, 3, "three messages")
      Grpc.closeStream(stream)
    }
  }
  Grpc.closeChannel(ch)
  stopJavaServer(server)
}

test "tls: Grpc.Client without the CA is UNAVAILABLE, and TlsTrustInsecure reaches the same grpc-java server" {
  val server = startJavaTlsServer(false)
  val untrusting = openLyric(server, Grpc.defaultChannelOptions())
  match lyricUnary(untrusting, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "the test CA is not in the system trust store")
    case Std.Core.Err(st) -> assertEqualInt(code(st), 14, "UNAVAILABLE")
  }
  Grpc.closeChannel(untrusting)
  val o = Grpc.defaultChannelOptions()
  o.trust = TlsTrustInsecure
  val insecure = openLyric(server, o)
  match lyricUnary(insecure, "Echo", bytesOf([3, 4, 5])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 3, "echoed with verification off")
    case Std.Core.Err(st) -> assertTrue(false, "insecure: " + st.message)
  }
  Grpc.closeChannel(insecure)
  stopJavaServer(server)
}

test "tls: Grpc.Client with a client identity reaches a mutual-TLS grpc-java server, and one without is UNAVAILABLE" {
  val server = startJavaTlsServer(true)
  val withId = pinned()
  withId.identity = Some(value = clientIdentity())
  val ch = openLyric(server, withId)
  match lyricUnary(ch, "Echo", bytesOf([6, 7])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 2, "echoed over mutual TLS")
    case Std.Core.Err(st) -> assertTrue(false, "mTLS: " + st.message)
  }
  Grpc.closeChannel(ch)
  val bare = openLyric(server, pinned())
  match lyricUnary(bare, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(
      false,
      "a server that requires a client certificate must refuse a client without one"
    )
    case Std.Core.Err(st) -> assertEqualInt(code(st), 14, "UNAVAILABLE")
  }
  Grpc.closeChannel(bare)
  stopJavaServer(server)
}

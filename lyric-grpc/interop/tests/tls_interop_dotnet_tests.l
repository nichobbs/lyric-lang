//! tests/tls_interop_dotnet_tests.l — `Grpc.Server` over TLS, driven by
//! `Grpc.Net.Client` (#9404).
//!
//! The independent peer's side of the TLS layer: the handshake with ALPN `h2`
//! on .NET's SslStream, CA pinning with the hostname check on, mutual TLS and
//! the failure to connect. The SDK client is `Grpc.Interop.Net`'s binding,
//! called directly: lyric-grpc's own client is not involved. There is no
//! independent .NET gRPC server in this project, so the `Grpc.Client` ->
//! SDK-server direction is covered on the JVM only (`tls_interop_jvm_tests.l`,
//! grpc-java).
@cfg(target = "dotnet")
@test_module
package Grpc.TlsInteropDotnetTests

import Std.Core
import Std.Collections
import Std.Testing
import Std.Tls
import Grpc
import Grpc.Types
import Grpc.Interop.Net
import Grpc.Interop.TlsFixtures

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

func startServer(requireClientCert: in Bool): GrpcServerHandle {
  var r = Grpc.create()
  r = Grpc.addUnary(r, "test.Echo", "Echo", echo)
  r = Grpc.addUnary(r, "test.Echo", "Fail", fail)
  r = Grpc.addServerStreaming(r, "test.Echo", "Count", count)
  Grpc.startHandleTlsAt(r, "127.0.0.1", 0, serverTlsConfig(requireClientCert))
}

func open(server: in GrpcServerHandle, host: in String, caPem: in String, certPem: in String, keyPem: in String): Int {
  val address = "https://" + host + ":" + Grpc.serverPort(server).toString()
  match Grpc.Interop.Net.netOpenChannelTls(address, caPem, certPem, keyPem) {
    case Std.Core.Ok(ch) -> ch
    case Std.Core.Err(m) -> panic("netOpenChannelTls failed: " + m)
  }
}

func unary(ch: in Int, method: in String, payload: in slice[Byte]): Result[slice[Byte], GrpcStatus] {
  Grpc.Interop.Net.netCallUnary(ch, "test.Echo", method, payload, 10000, "")
}

func code(st: in GrpcStatus): Int {
  statusCodeToInt(st.code)
}

test "tls: a Grpc.Net.Client that pins the CA reaches Grpc.Server over ALPN h2: unary, large message, server stream, error status" {
  val server = startServer(false)
  val ch = open(server, "127.0.0.1", caCertPem, "", "")
  match unary(ch, "Echo", bytesOf([1, 2, 3])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 3, "small")
    case Std.Core.Err(st) -> assertTrue(false, "small: " + st.message)
  }
  val big = repeated(1500000)
  match unary(ch, "Echo", big) {
    case Std.Core.Ok(r) -> {
      assertEqualInt(r.length, 1500000, "1.5 MB")
      assertEqualInt(r[1499999].toInt(), big[1499999].toInt(), "intact")
    }
    case Std.Core.Err(st) -> assertTrue(false, "big: " + st.message)
  }
  match unary(ch, "Fail", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "expected NOT_FOUND")
    case Std.Core.Err(st) -> assertEqualInt(code(st), 5, "NOT_FOUND")
  }
  match Grpc.Interop.Net.netOpenServerStream(ch, "test.Echo", "Count", bytesOf([4]), 10000, "") {
    case Std.Core.Err(st) -> assertTrue(false, "open: " + st.message)
    case Std.Core.Ok(stream) -> {
      var seen = 0
      var running = true
      while running {
        match Grpc.Interop.Net.netNextStreamMessage(stream) {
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
      Grpc.Interop.Net.netCloseStream(stream)
    }
  }
  Grpc.Interop.Net.netCloseChannel(ch)
  Grpc.stop(server, 1000)
}

test "tls: a Grpc.Net.Client that does not trust the server certificate fails the handshake" {
  val server = startServer(false)
  val ch = open(server, "127.0.0.1", "", "", "")
  match unary(ch, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(false, "the test CA is not in the system trust store")
    case Std.Core.Err(st) -> {
      // Grpc.Net.Client reports a failed certificate validation as INTERNAL
      // (the SslStream authentication error), where grpc-java says UNAVAILABLE.
      assertTrue(code(st) == 13 or code(st) == 14, "the call fails at the handshake: " + st.message)
    }
  }
  Grpc.Interop.Net.netCloseChannel(ch)
  Grpc.stop(server, 1000)
}

test "tls: a Grpc.Net.Client with a client identity reaches a mutual-TLS Grpc.Server, and one without is UNAVAILABLE" {
  val server = startServer(true)
  val withId = open(server, "127.0.0.1", caCertPem, clientCertPem, clientKeyPem)
  match unary(withId, "Echo", bytesOf([6, 7])) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 2, "echoed over mutual TLS")
    case Std.Core.Err(st) -> assertTrue(false, "mTLS: " + st.message)
  }
  Grpc.Interop.Net.netCloseChannel(withId)
  val without = open(server, "127.0.0.1", caCertPem, "", "")
  match unary(without, "Echo", bytesOf([1])) {
    case Std.Core.Ok(_) -> assertTrue(
      false,
      "a server that requires a client certificate must refuse a client without one"
    )
    case Std.Core.Err(st) -> assertEqualInt(code(st), 14, "UNAVAILABLE")
  }
  Grpc.Interop.Net.netCloseChannel(without)
  Grpc.stop(server, 1000)
}

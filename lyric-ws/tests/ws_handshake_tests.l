//! tests/ws_handshake_tests.l — unit tests for `Ws.Handshake`, the pure-Lyric
//! RFC 6455 upgrade-handshake parser (docs/62-jsonrpc-mcp.md §6).
//!
//! Covers the RFC 6455 §1.3 accept-key worked example, request-line/header
//! parsing (path/query split, required-header validation), and the
//! leftover-bytes contract `parseHandshakeRequest` exposes for a client that
//! doesn't wait for the `101` response.
@test_module
package Ws.WsHandshakeTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Testing
import Ws.Handshake

func crlf(): String {
  "\r\n"
}

func validRequestText(path: in String): String {
  "GET " + path + " HTTP/1.1" + crlf() + "Host: example.com" + crlf() + "Upgrade: websocket" + crlf() +
    "Connection: Upgrade" +
    crlf() +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" +
    crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
}

// ─── RFC 6455 §1.3 worked example ──────────────────────────────────────────
test "computeAcceptKey matches the RFC 6455 1.3 worked example" {
  val accept = computeAcceptKey("dGhlIHNhbXBsZSBub25jZQ==")
  assertEqual(accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "RFC 6455 1.3 Sec-WebSocket-Accept example")
}

test "buildAcceptResponse embeds the computed accept key" {
  val resp = buildAcceptResponse("dGhlIHNhbXBsZSBub25jZQ==")
  val text = match tryDecodeUtf8(resp) {
    case Some(t) -> t
    case None -> {
      assertTrue(false, "response is not valid UTF-8")
      ""
    }
  }
  assertTrue(text.startsWith("HTTP/1.1 101 Switching Protocols\r\n"), "101 status line")
  assertTrue(text.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="), "accept key header present")
  assertTrue(text.contains("Upgrade: websocket"), "Upgrade header present")
  assertTrue(text.endsWith("\r\n\r\n"), "response terminates with a blank line")
}

// ─── Request parsing (happy path) ──────────────────────────────────────────
test "parseHandshakeRequest parses a well-formed upgrade request" {
  val raw = encodeUtf8(validRequestText("/ws"))
  val result = match parseHandshakeRequest(raw) {
    case Ok(r) -> r
    case Err(e) -> {
      assertTrue(false, "expected Ok, got Err: " + e)
      panic("unreachable")
    }
  }
  assertEqual(result.request.path, "/ws", "path parsed")
  assertEqual(result.request.query, "", "no query string")
  assertEqual(result.request.secWebSocketKey, "dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Key parsed")
  assertEqualInt(result.leftover.length, 0, "no leftover bytes when the buffer ends at the header terminator")
}

test "parseHandshakeRequest splits path and query" {
  val raw = encodeUtf8(validRequestText("/ws?token=abc&x=1"))
  val result = match parseHandshakeRequest(raw) {
    case Ok(r) -> r
    case Err(e) -> {
      assertTrue(false, "expected Ok, got Err: " + e)
      panic("unreachable")
    }
  }
  assertEqual(result.request.path, "/ws", "path excludes the query string")
  assertEqual(result.request.query, "token=abc&x=1", "query string parsed")
}

test "parseHandshakeRequest retains bytes past the header terminator" {
  val extra = "EXTRA-FRAME-BYTES"
  val raw = encodeUtf8(validRequestText("/ws") + extra)
  val result = match parseHandshakeRequest(raw) {
    case Ok(r) -> r
    case Err(e) -> {
      assertTrue(false, "expected Ok, got Err: " + e)
      panic("unreachable")
    }
  }
  val leftoverText = match tryDecodeUtf8(result.leftover) { case Some(t) -> t; case None -> "" }
  assertEqual(leftoverText, extra, "bytes past the header terminator are preserved, not discarded")
}

// ─── Request parsing (rejections) ──────────────────────────────────────────
test "parseHandshakeRequest rejects a non-GET method" {
  val text = "POST /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf() + "Connection: Upgrade" + crlf() +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" +
    crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of a non-GET method")
    case Err(_) -> assertTrue(true, "non-GET rejected")
  }
}

test "parseHandshakeRequest rejects a missing Upgrade header" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Connection: Upgrade" + crlf() +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" +
    crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of a missing Upgrade header")
    case Err(_) -> assertTrue(true, "missing Upgrade rejected")
  }
}

test "parseHandshakeRequest rejects a Connection header without the upgrade token" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf() + "Connection: keep-alive" + crlf() +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" +
    crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of a Connection header lacking 'upgrade'")
    case Err(_) -> assertTrue(true, "Connection without upgrade token rejected")
  }
}

test "parseHandshakeRequest rejects an unsupported Sec-WebSocket-Version" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf() + "Connection: Upgrade" + crlf() +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" +
    crlf() +
    "Sec-WebSocket-Version: 8" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of Sec-WebSocket-Version 8")
    case Err(_) -> assertTrue(true, "unsupported version rejected")
  }
}

test "parseHandshakeRequest rejects a missing Sec-WebSocket-Key" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf() + "Connection: Upgrade" + crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of a missing Sec-WebSocket-Key")
    case Err(_) -> assertTrue(true, "missing key rejected")
  }
}

test "parseHandshakeRequest rejects a Sec-WebSocket-Key that doesn't decode to 16 bytes" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf() + "Connection: Upgrade" + crlf() +
    "Sec-WebSocket-Key: dG9vc2hvcnQ=" +
    crlf() +
    "Sec-WebSocket-Version: 13" +
    crlf() +
    crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of a wrong-length key")
    case Err(_) -> assertTrue(true, "wrong-length key rejected")
  }
}

test "parseHandshakeRequest rejects a buffer with no header terminator" {
  val text = "GET /ws HTTP/1.1" + crlf() + "Upgrade: websocket" + crlf()
  match parseHandshakeRequest(encodeUtf8(text)) {
    case Ok(_) -> assertTrue(false, "expected rejection of an incomplete header block")
    case Err(_) -> assertTrue(true, "incomplete header block rejected")
  }
}

test "buildRejectResponse produces a bodyless error response" {
  val resp = buildRejectResponse(400, "Bad Request")
  val text = match tryDecodeUtf8(resp) { case Some(t) -> t; case None -> "" }
  assertTrue(text.startsWith("HTTP/1.1 400 Bad Request\r\n"), "400 status line")
  assertTrue(text.contains("Content-Length: 0"), "bodyless response")
}

// ─── findHeaderTerminator ───────────────────────────────────────────────────
test "findHeaderTerminator locates the blank-line terminator" {
  val bytes = encodeUtf8("GET / HTTP/1.1\r\nHost: x\r\n\r\nEXTRA")
  match findHeaderTerminator(bytes) {
    case Some(idx) -> {
      val headerLen = "GET / HTTP/1.1\r\nHost: x\r\n\r\n".length
      assertEqualInt(idx, headerLen, "terminator offset excludes trailing bytes")
    }
    case None -> assertTrue(false, "expected a terminator to be found")
  }
}

test "findHeaderTerminator returns None for an incomplete header block" {
  val bytes = encodeUtf8("GET / HTTP/1.1\r\nHost: x\r\n")
  match findHeaderTerminator(bytes) {
    case Some(_) -> assertTrue(false, "expected None for an incomplete header block")
    case None -> assertTrue(true, "correctly reports incomplete")
  }
}

// ─── Headers and the Origin policy (#7243) ─────────────────────────────────────
func upgradeRequest(extraHeaders: in String): slice[Byte] {
  encodeUtf8(
    "GET /ws HTTP/1.1\r\nHost: example.com\r\n" + extraHeaders +
      "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" +
      "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
  )
}

test "parseHandshakeRequest keeps every header under its lower-cased name" {
  match parseHandshakeRequest(upgradeRequest("Origin: https://example.com\r\nX-Trace: a\r\nx-trace: b\r\n")) {
    case Err(e) -> assertTrue(false, "a valid request must parse: " + e)
    case Ok(r) -> {
      assertEqual(mapGetOr(r.request.headers, "origin"), "https://example.com", "origin")
      assertEqual(mapGetOr(r.request.headers, "host"), "example.com", "host")
      assertEqual(mapGetOr(r.request.headers, "x-trace"), "a, b", "a repeated header is joined, not a crash")
    }
  }
}

func mapGetOr(m: in Map[String, String], k: in String): String {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> ""
  }
}

test "originAllowed: same origin, explicit list, opt-out, and no Origin" {
  val none: slice[String] = []
  assertTrue(originAllowed("", "example.com", none), "a non-browser client sends no Origin")
  assertTrue(originAllowed("https://example.com", "example.com", none), "same origin")
  assertTrue(originAllowed("http://127.0.0.1:8080", "127.0.0.1:8080", none), "same origin with a port")
  assertTrue(originAllowed("https://EXAMPLE.com", "example.com", none), "hosts compare case-insensitively")
  assertFalse(originAllowed("https://evil.example", "example.com", none), "cross-site")
  assertFalse(originAllowed("https://example.com:8443", "example.com", none), "a different port is a different origin")
  assertFalse(originAllowed("null", "example.com", none), "an opaque origin")
  assertFalse(originAllowed("https://example.com", "", none), "no Host to compare against")
  assertTrue(originAllowed("https://app.example.com", "api.example.com", ["https://APP.example.com"]), "listed origin")
  assertFalse(originAllowed("https://evil.example", "api.example.com", ["https://app.example.com"]), "unlisted origin")
  assertTrue(originAllowed("https://evil.example", "api.example.com", ["*"]), "explicit opt-out")
}

test "originAllowedFor: a sibling port on the same host" {
  val none: slice[String] = []
  val http: slice[Int] = [8080]
  assertTrue(originAllowedFor("http://127.0.0.1:8080", "127.0.0.1:8081", none, http), "the page's own port")
  assertTrue(
    originAllowedFor("http://LOCALHOST:8080", "localhost:8081", none, http),
    "hosts compare case-insensitively"
  )
  assertTrue(originAllowedFor("http://[::1]:8080", "[::1]:8081", none, http), "an IPv6 literal")
  assertTrue(originAllowedFor("http://example.com", "example.com:8081", none, [80]), "the scheme's default port")
  assertTrue(originAllowedFor("https://example.com", "example.com:8081", none, [443]), "https defaults to 443")
  assertTrue(originAllowedFor("http://127.0.0.1:8081", "127.0.0.1:8081", none, http), "same origin still allowed")
  assertFalse(originAllowedFor("http://127.0.0.1:9090", "127.0.0.1:8081", none, http), "an unlisted port")
  assertFalse(
    originAllowedFor("http://evil.example:8080", "127.0.0.1:8081", none, http),
    "another host on a listed port"
  )
  assertFalse(
    originAllowedFor("http://127.0.0.1:8080", "127.0.0.1:8081", none, []),
    "no sibling ports: same origin only"
  )
  assertFalse(originAllowedFor("null", "127.0.0.1:8081", none, http), "an opaque origin")
  assertFalse(originAllowedFor("http://127.0.0.1:x", "127.0.0.1:8081", none, http), "a malformed port")
  assertFalse(originAllowedFor("http://127.0.0.1:8080", "", none, http), "no Host to compare against")
}

// ─── permessage-deflate negotiation (RFC 7692, D1507) ────────────────────────
val deflateAnswer: String = "permessage-deflate; server_no_context_takeover; client_no_context_takeover"

func negotiated(header: in String): String {
  match negotiatePerMessageDeflate(header) {
    case Some(v) -> v
    case None -> "<declined>"
  }
}

test "negotiatePerMessageDeflate accepts the offers a browser and other clients send" {
  assertEqual(negotiated("permessage-deflate"), deflateAnswer, "the bare offer")
  assertEqual(negotiated("permessage-deflate; client_max_window_bits"), deflateAnswer, "Chrome and Firefox")
  assertEqual(negotiated("permessage-deflate; client_max_window_bits=12"), deflateAnswer, "a valued client window")
  assertEqual(
    negotiated("permessage-deflate; server_no_context_takeover; client_no_context_takeover"),
    deflateAnswer,
    "both takeover flags"
  )
  assertEqual(
    negotiated("permessage-deflate; server_max_window_bits=15"),
    "permessage-deflate; server_no_context_takeover; server_max_window_bits=15; client_no_context_takeover",
    "the full server window is echoed"
  )
  assertEqual(
    negotiated("permessage-deflate; server_max_window_bits=10"),
    "permessage-deflate; server_no_context_takeover; server_max_window_bits=10; client_no_context_takeover",
    "a smaller server window is honoured by the compressor and echoed"
  )
  assertEqual(negotiated("  Permessage-Deflate ;  Client_Max_Window_Bits "), deflateAnswer, "case and spacing")
}

test "negotiatePerMessageDeflate declines what the server cannot honour and takes the next acceptable offer" {
  assertEqual(negotiated(""), "<declined>", "no header")
  assertEqual(negotiated("x-webkit-deflate-frame"), "<declined>", "another extension")
  assertEqual(negotiated("permessage-deflate; server_max_window_bits"), "<declined>", "a server window with no value")
  assertEqual(negotiated("permessage-deflate; server_max_window_bits=99"), "<declined>", "a window out of range")
  assertEqual(negotiated("permessage-deflate; client_max_window_bits=3"), "<declined>", "a client window out of range")
  assertEqual(negotiated("permessage-deflate; server_no_context_takeover=1"), "<declined>", "a flag with a value")
  assertEqual(negotiated("permessage-deflate; unknown_parameter"), "<declined>", "an unknown parameter")
  assertEqual(
    negotiated("permessage-deflate; client_no_context_takeover; client_no_context_takeover"),
    "<declined>",
    "a repeated parameter"
  )
  assertEqual(
    negotiated("permessage-deflate; server_max_window_bits=99, permessage-deflate"),
    deflateAnswer,
    "the second offer"
  )
}

test "buildAcceptResponseWithExtensions adds the extensions header to the 101" {
  val text = match tryDecodeUtf8(buildAcceptResponseWithExtensions("dGhlIHNhbXBsZSBub25jZQ==", deflateAnswer)) {
    case Some(s) -> s
    case None -> ""
  }
  assertTrue(text.startsWith("HTTP/1.1 101 Switching Protocols\r\n"), "a 101")
  assertTrue(text.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="), "the accept key of RFC 6455 1.3")
  assertTrue(text.contains("Sec-WebSocket-Extensions: " + deflateAnswer + "\r\n\r\n"), "the answer ends the head")
}

// ─── permessage-deflate with context takeover (D1522) ────────────────────────
func contextHeader(header: in String, takeover: in Bool, bits: in Int): String {
  match negotiateDeflateContext(header, takeover, bits) {
    case Some(n) -> n.header
    case None -> "<declined>"
  }
}

test "negotiateDeflateContext keeps a window in each direction the client allows" {
  assertEqual(
    contextHeader("permessage-deflate; client_max_window_bits", true, 12),
    "permessage-deflate; client_max_window_bits=12",
    "Chrome's offer: both directions keep a 12-bit window"
  )
  assertEqual(
    contextHeader("permessage-deflate; client_max_window_bits=10", true, 12),
    "permessage-deflate; client_max_window_bits=10",
    "the client's own smaller window is kept"
  )
  assertEqual(
    contextHeader("permessage-deflate; client_max_window_bits=15", true, 9),
    "permessage-deflate; client_max_window_bits=9",
    "the server's smaller window limits the client's"
  )
  assertEqual(
    contextHeader("permessage-deflate; server_no_context_takeover; client_max_window_bits", true, 12),
    "permessage-deflate; server_no_context_takeover; client_max_window_bits=12",
    "a client that asks the server to keep no window is obeyed, and may keep its own"
  )
  assertEqual(
    contextHeader("permessage-deflate; client_no_context_takeover; client_max_window_bits", true, 12),
    "permessage-deflate; client_no_context_takeover",
    "a client that keeps no window of its own is told so and no size"
  )
  assertEqual(
    contextHeader("permessage-deflate; server_max_window_bits=9", true, 12),
    "permessage-deflate; server_max_window_bits=9; client_no_context_takeover",
    "the server's window is limited by the offer, and a client that sent no window size gets none kept for it"
  )
  assertEqual(
    contextHeader("permessage-deflate", true, 15),
    "permessage-deflate",
    "with the full window a client with no window parameter may keep one"
  )
  assertEqual(
    contextHeader("permessage-deflate; client_max_window_bits", false, 12),
    "permessage-deflate; server_no_context_takeover; client_no_context_takeover",
    "takeover off: the stateless answer"
  )
}

test "negotiateDeflateContext reports what each direction keeps" {
  match negotiateDeflateContext("permessage-deflate; client_max_window_bits=10; server_max_window_bits=11", true, 12) {
    case Some(n) -> {
      assertTrue(n.serverTakeover and n.clientTakeover, "both directions keep a window")
      assertEqualInt(n.serverWindowBits, 11, "the smaller of the offer and the configuration")
      assertEqualInt(n.clientWindowBits, 10, "the client's window")
    }
    case None -> assertTrue(false, "an acceptable offer")
  }
  match negotiateDeflateContext("permessage-deflate; server_no_context_takeover", true, 12) {
    case Some(n) -> {
      assertFalse(n.serverTakeover, "the server keeps none")
      assertFalse(n.clientTakeover, "and a client that sent no size gets none kept")
    }
    case None -> assertTrue(false, "an acceptable offer")
  }
}

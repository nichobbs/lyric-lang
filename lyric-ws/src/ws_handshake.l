//! ws_handshake.l — pure-Lyric RFC 6455 WebSocket upgrade handshake.
//!
//! A minimal HTTP/1.1 GET parser scoped to exactly the WebSocket upgrade
//! request shape (request line + headers, no body) — not a general HTTP
//! parser (that's `Std.HttpEngine`'s job; a full request/response FSM with
//! chunked bodies is unneeded overhead for a handshake that is always a
//! small, header-only GET). Target-independent except for the RFC 6455
//! `Sec-WebSocket-Accept` derivation, which routes through the cross-target
//! `Std.Hash.sha1OfBytes` (docs/62-jsonrpc-mcp.md §6).
//!
//! `Sec-WebSocket-Accept` is `Base64(SHA-1(Sec-WebSocket-Key + GUID))`
//! (RFC 6455 §1.3). `Std.Hash.sha1OfBytes` returns a hex string (matching
//! `sha256OfBytes`/`sha512OfBytes`'s shape), so `computeAcceptKey` hex-decodes
//! it back to the raw 20-byte digest before Base64-encoding — SHA-1's own
//! weaknesses don't matter here (see `Std.Hash.sha1OfBytes`'s doc comment).
@runtime_checked
@pure
package Ws.Handshake

import Std.Core
import Std.Collections
import Std.String
import Std.Encoding
import Std.Hash
import Std.Parse

// The RFC 6455 §1.3 magic GUID appended to the client's Sec-WebSocket-Key
// before hashing.
val wsGuid: String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

/// A parsed, validated WebSocket upgrade request.  `headers` holds every
/// request header under its lower-cased name; a repeated header's values
/// are joined with ", " (RFC 9110 §5.3).
@stable(since = "0.1")
pub record HandshakeRequest {
  path: String
  query: String
  secWebSocketKey: String
  headers: Map[String, String] = newMap()
}

/// `parseHandshakeRequest`'s result plus any bytes read past the header
/// terminator (`\r\n\r\n`) — a client that doesn't wait for the `101`
/// response before sending WebSocket frames (or a `hostRead` call that
/// simply returned more than the header block) leaves those bytes here so
/// the caller feeds them into the frame decoder instead of discarding them.
@stable(since = "0.1")
pub record HandshakeResult {
  request: HandshakeRequest
  leftover: slice[Byte]
}

/// Compute `Sec-WebSocket-Accept` for a client's `Sec-WebSocket-Key`
/// (RFC 6455 §1.3 / §4.2.2 item 5.4).
@stable(since = "0.1")
pub func computeAcceptKey(secWebSocketKey: in String): String {
  val digestHex = sha1OfBytes(encodeUtf8(secWebSocketKey + wsGuid))
  match tryDecodeHex(digestHex) {
    case Some(bytes) -> encodeBase64(bytes)
    case None -> panic("Ws.Handshake.computeAcceptKey: sha1OfBytes returned malformed hex (unreachable)")
  }
}

/// The successful `101 Switching Protocols` upgrade response.
@stable(since = "0.1")
pub func buildAcceptResponse(secWebSocketKey: in String): slice[Byte] {
  val accept = computeAcceptKey(secWebSocketKey)
  val text = "HTTP/1.1 101 Switching Protocols\r\n" + "Upgrade: websocket\r\n" + "Connection: Upgrade\r\n" +
    "Sec-WebSocket-Accept: " +
    accept +
    "\r\n\r\n"
  encodeUtf8(text)
}

/// The `101` response of `buildAcceptResponse` with a negotiated
/// `Sec-WebSocket-Extensions` header (`extensions`, from
/// `negotiatePerMessageDeflate`).
@stable(since = "0.5")
pub func buildAcceptResponseWithExtensions(secWebSocketKey: in String, extensions: in String): slice[Byte] {
  val accept = computeAcceptKey(secWebSocketKey)
  val text = "HTTP/1.1 101 Switching Protocols\r\n" + "Upgrade: websocket\r\n" + "Connection: Upgrade\r\n" +
    "Sec-WebSocket-Accept: " +
    accept +
    "\r\n" +
    "Sec-WebSocket-Extensions: " +
    extensions +
    "\r\n\r\n"
  encodeUtf8(text)
}

// permessage-deflate (RFC 7692). With `takeover` off the server keeps no compression window
// between messages and answers every acceptable offer with both `*_no_context_takeover`
// parameters (section 7.1.1.1 lets it add `client_no_context_takeover` unasked): each message is
// an independent DEFLATE stream. With it on, each direction keeps a sliding window of the last
// `2^bits` bytes (D1522): the server's compressor window is limited by its configuration and by a
// `server_max_window_bits` offer; the window of the client's compressor, which the server must
// hold to inflate, is limited by `client_max_window_bits` when the client offered the parameter,
// and a client that did not is told `client_no_context_takeover` unless the server's window is the
// full 15 bits.
val deflateExtensionName: String = "permessage-deflate"

func windowBitsValue(value: in String): Option[Int] {
  match parseOptInt(trim(replace(value, "\"", ""))) {
    case Some(n) -> if n >= 8 and n <= 15 { Some(value = n) } else { None }
    case None -> None
  }
}

// One parsed `permessage-deflate` offer.
record DeflateOffer {
  serverNoTakeover: Bool
  clientNoTakeover: Bool
  serverBits: Option[Int]
  clientBitsOffered: Bool
  clientBits: Option[Int]
}

// An offer this server can honour: a known parameter set, no repeats, every window size a value
// from 8 to 15 (a `client_max_window_bits` may be bare). None for an offer to decline.
func parseDeflateOffer(offer: in String): Option[DeflateOffer] {
  val parts = split(offer, ";")
  if trim(toLower(parts[0])) != deflateExtensionName {
    return None
  }
  val seen: List[String] = newList()
  var serverNo = false
  var clientNo = false
  var serverBits: Option[Int] = None
  var clientOffered = false
  var clientBits: Option[Int] = None
  var i = 1
  while i < parts.length {
    val param = trim(parts[i])
    if param.length > 0 {
      val eq = indexOfRaw(param, "=")
      val name = if eq >= 0 { toLower(trim(substring(param, 0, eq))) } else { toLower(param) }
      val value = if eq >= 0 { trim(substring(param, eq + 1)) } else { "" }
      if seen.contains(name) {
        return None
      }
      seen.add(name)
      if name == "server_no_context_takeover" or name == "client_no_context_takeover" {
        if eq >= 0 {
          return None
        }
        if name == "server_no_context_takeover" {
          serverNo = true
        } else {
          clientNo = true
        }
      } else if name == "server_max_window_bits" {
        match windowBitsValue(value) {
          case Some(n) -> {
            serverBits = Some(value = n)
          }
          case None -> return None
        }
      } else if name == "client_max_window_bits" {
        clientOffered = true
        if eq >= 0 {
          match windowBitsValue(value) {
            case Some(n) -> {
              clientBits = Some(value = n)
            }
            case None -> return None
          }
        }
      } else {
        return None
      }
    }
    i = i + 1
  }
  Some(
    value = DeflateOffer(
      serverNoTakeover = serverNo,
      clientNoTakeover = clientNo,
      serverBits = serverBits,
      clientBitsOffered = clientOffered,
      clientBits = clientBits
    )
  )
}

/// What a `Sec-WebSocket-Extensions` negotiation settled (`negotiateDeflateContext`).
@experimental
pub record DeflateNegotiation {
  /// The response header value.
  header: String
  /// Whether the server keeps its compression window between messages.
  serverTakeover: Bool
  /// The window of the server's compressor, 8 to 15 bits.
  serverWindowBits: Int
  /// Whether the client keeps its window between messages, so the server must hold one to inflate.
  clientTakeover: Bool
  /// The window of the client's compressor the server must be able to read back into, 8 to 15 bits.
  clientWindowBits: Int
}

func minInt(a: in Int, b: in Int): Int = if a < b { a } else { b }

/// The first acceptable `permessage-deflate` offer of a `Sec-WebSocket-Extensions` header, with the
/// response to send and the context each direction then keeps (RFC 7692 section 7.1). `takeover`
/// says whether the server will keep a window between messages, `windowBits` (8 to 15) how large
/// its own window is and how large a window it will hold for the client. `None` when the header
/// offers nothing acceptable. The caller decides whether compression is enabled at all.
@experimental
pub func negotiateDeflateContext(
  extensionsHeader: in String, takeover: in Bool, windowBits: in Int
): Option[DeflateNegotiation]
  requires: windowBits >= 8 and windowBits <= 15
{
  val offers = split(extensionsHeader, ",")
  var i = 0
  while i < offers.length {
    match parseDeflateOffer(offers[i]) {
      case None -> ()
      case Some(offer) -> {
        val serverTakeover = takeover and not offer.serverNoTakeover
        val offeredServerBits = match offer.serverBits { case Some(n) -> n; case None -> 15 }
        val serverBits = if serverTakeover { minInt(windowBits, offeredServerBits) } else { offeredServerBits }
        var clientTakeover = false
        var clientBits = 15
        var clientParam = ""
        if takeover and not offer.clientNoTakeover {
          if offer.clientBitsOffered {
            val offeredClient = match offer.clientBits { case Some(n) -> n; case None -> 15 }
            clientBits = minInt(windowBits, offeredClient)
            clientTakeover = true
            clientParam = "; client_max_window_bits=" + clientBits.toString()
          } else if windowBits == 15 {
            clientTakeover = true
          }
        }
        var header = deflateExtensionName
        if not serverTakeover {
          header = header + "; server_no_context_takeover"
        }
        if isSome(offer.serverBits) {
          header = header + "; server_max_window_bits=" + serverBits.toString()
        }
        if not clientTakeover {
          header = header + "; client_no_context_takeover"
        } else {
          header = header + clientParam
        }
        return Some(
          value = DeflateNegotiation(
            header = header,
            serverTakeover = serverTakeover,
            serverWindowBits = serverBits,
            clientTakeover = clientTakeover,
            clientWindowBits = clientBits
          )
        )
      }
    }
    i = i + 1
  }
  None
}

/// The first acceptable `permessage-deflate` offer of a `Sec-WebSocket-Extensions` header, answered
/// for a server that keeps no window between messages: the response header value
/// (`permessage-deflate; server_no_context_takeover; client_no_context_takeover`, with
/// `server_max_window_bits` echoed when it was offered), or `None` when no offer is acceptable.
/// The caller decides whether compression is enabled at all.
@stable(since = "0.5")
pub func negotiatePerMessageDeflate(extensionsHeader: in String): Option[String] {
  match negotiateDeflateContext(extensionsHeader, false, 15) {
    case Some(n) -> Some(value = n.header)
    case None -> None
  }
}

/// A minimal bodyless error response for a rejected handshake.
@stable(since = "0.1")
pub func buildRejectResponse(status: in Int, reason: in String): slice[Byte] {
  val safeReason = reason.replace("\r", " ").replace("\n", " ")
  val text = "HTTP/1.1 " + status.toString() + " " + safeReason + "\r\n" + "Connection: close\r\n" +
    "Content-Length: 0\r\n\r\n"
  encodeUtf8(text)
}

/// Find the end (exclusive) of the header block — the byte offset just past
/// the terminating `\r\n\r\n` — or `None` if `bytes` doesn't yet contain one.
/// A transport driver uses this to know when to stop accumulating reads and
/// hand the buffer to `parseHandshakeRequest`.
@stable(since = "0.1")
pub func findHeaderTerminator(bytes: in slice[Byte]): Option[Int] {
  var i = 0
  while i + 3 < bytes.length {
    if bytes[i].toInt() == 13 and bytes[i + 1].toInt() == 10 and bytes[i + 2].toInt() == 13 and bytes[i + 3].toInt() == 10 {
      return Some(value = i + 4)
    }
    i = i + 1
  }
  None
}

func splitTargetPathQuery(target: in String): HandshakeRequest {
  match indexOf(target, "?") {
    case Some(q) -> HandshakeRequest(
      path = substring(target, 0, q),
      query = substring(target, q + 1),
      secWebSocketKey = ""
    )
    case None -> HandshakeRequest(path = target, query = "", secWebSocketKey = "")
  }
}

// Every header value this parser needs is looked up by a lower-cased name
// (HTTP header names are case-insensitive, RFC 9110 5.1) — `headers` stores
// lower-cased keys, matching the case-insensitive lookup contract.
func requireHeaderContains(
  headers: in Map[String, String],
  name: in String,
  mustContainLower: in String,
  what: in String,
): Option[String] {
  match mapGet(headers, name) {
    case None -> Some(value = "missing required header: " + what)
    case Some(value) -> {
      if contains(toLower(value), mustContainLower) {
        None
      } else {
        Some(value = "malformed " + what + " header: " + value)
      }
    }
  }
}

func parseHeaderLines(lines: in slice[String], startAt: in Int): Result[Map[String, String], String] {
  val headers: Map[String, String] = newMap()
  var i = startAt
  var done = false
  while i < lines.length and not done {
    val line = lines[i]
    if line == "" {
      done = true
    } else {
      match indexOf(line, ":") {
        case None -> return Err(error = "malformed header line: " + line)
        case Some(idx) -> {
          val name = toLower(trim(substring(line, 0, idx)))
          val value = trim(substring(line, idx + 1))
          if name.length == 0 {
            return Err(error = "empty header field-name in line: " + line)
          }
          // A repeated header used to reach `Map.add` and throw, aborting the
          // connection's handler task (#7243).
          match mapGet(headers, name) {
            case Some(prev) -> {
              headers[name] = prev + ", " + value
            }
            case None -> headers.add(name, value)
          }
        }
      }
    }
    i = i + 1
  }
  if not done {
    return Err(error = "handshake request is missing its terminating blank line")
  }
  Ok(value = headers)
}

func validateWebSocketHeaders(headers: in Map[String, String]): Result[String, String] {
  match requireHeaderContains(headers, "upgrade", "websocket", "Upgrade") {
    case Some(e) -> return Err(error = e)
    case None -> ()
  }
  match requireHeaderContains(headers, "connection", "upgrade", "Connection") {
    case Some(e) -> return Err(error = e)
    case None -> ()
  }
  match mapGet(headers, "sec-websocket-version") {
    case None -> return Err(error = "missing required header: Sec-WebSocket-Version")
    case Some(v) -> {
      if v != "13" {
        return Err(error = "unsupported Sec-WebSocket-Version: " + v + " (only 13 is supported)")
      }
    }
  }
  match mapGet(headers, "sec-websocket-key") {
    case None -> Err(error = "missing required header: Sec-WebSocket-Key")
    case Some(key) -> {
      match tryDecodeBase64(key) {
        case None -> Err(error = "Sec-WebSocket-Key is not valid Base64")
        case Some(raw) -> {
          if raw.length != 16 {
            Err(error = "Sec-WebSocket-Key must decode to exactly 16 bytes")
          } else {
            Ok(value = key)
          }
        }
      }
    }
  }
}

func parseRequestLine(line: in String): Result[String, String] {
  val parts = split(line, " ")
  if parts.length != 3 {
    return Err(error = "malformed request line: " + line)
  }
  if parts[0] != "GET" {
    return Err(error = "WebSocket upgrade request must use GET, got: " + parts[0])
  }
  if parts[2] != "HTTP/1.1" {
    return Err(error = "WebSocket upgrade request must be HTTP/1.1, got: " + parts[2])
  }
  Ok(value = parts[1])
}

/// Parse and validate a WebSocket upgrade request out of `bytes` — the
/// header block INCLUDING the terminating `\r\n\r\n` (as located by
/// `findHeaderTerminator`), plus any bytes that follow it. Validates the
/// request line (`GET <target> HTTP/1.1`), `Upgrade: websocket`,
/// a `Connection` header containing the `upgrade` token,
/// `Sec-WebSocket-Version: 13`, and a `Sec-WebSocket-Key` that Base64-decodes
/// to exactly 16 bytes (RFC 6455 §4.2.1). Returns `Err` with a human-readable
/// reason for any violation — the caller writes `buildRejectResponse` and
/// closes the connection rather than surfacing this as a WebSocket-level
/// error (the connection was never upgraded).
@stable(since = "0.1")
pub func parseHandshakeRequest(bytes: in slice[Byte]): Result[HandshakeResult, String] {
  val terminatorEnd = match findHeaderTerminator(bytes) {
    case Some(stop) -> stop
    case None -> return Err(error = "handshake request is missing its terminating blank line")
  }
  val headerBytes = bytes.slice(0, terminatorEnd)
  val leftover = bytes.slice(terminatorEnd, bytes.length)
  val text = match tryDecodeUtf8(headerBytes) {
    case Some(t) -> t
    case None -> return Err(error = "handshake request headers are not valid UTF-8/ASCII")
  }
  val lines = split(text, "\r\n")
  if lines.length < 1 {
    return Err(error = "empty handshake request")
  }
  val target = parseRequestLine(lines[0])?
  val headers = parseHeaderLines(lines, 1)?
  val key = validateWebSocketHeaders(headers)?
  val pathQuery = splitTargetPathQuery(target)
  Ok(
    value = HandshakeResult(
      request = HandshakeRequest(
        path = pathQuery.path,
        query = pathQuery.query,
        secWebSocketKey = key,
        headers = headers
      ),
      leftover = leftover
    )
  )
}

/// Validate a WebSocket upgrade request that another HTTP server has
/// already parsed: its request `target` (path plus optional `?query`) and
/// its headers under any letter case, a repeated header's values already
/// joined. Applies the same checks as `parseHandshakeRequest` after its
/// request line (`Upgrade`, `Connection`, `Sec-WebSocket-Version: 13`, and
/// the `Sec-WebSocket-Key` shape); the caller has already established that
/// the request is `GET` over HTTP/1.1. The returned request's `headers` are
/// keyed by lower-cased name, so a name that differs only in case is joined
/// with ", ".
@stable(since = "0.3")
pub func validateUpgradeRequest(target: in String, headers: in Map[String, String]): Result[HandshakeRequest, String] {
  val lowered: Map[String, String] = newMap()
  for name in mapKeys(headers) {
    match mapGet(headers, name) {
      case Some(value) -> {
        val key = toLower(name)
        match mapGet(lowered, key) {
          case Some(prev) -> {
            lowered[key] = prev + ", " + value
          }
          case None -> lowered.add(key, value)
        }
      }
      case None -> ()
    }
  }
  val key = validateWebSocketHeaders(lowered)?
  val pathQuery = splitTargetPathQuery(target)
  Ok(value = HandshakeRequest(path = pathQuery.path, query = pathQuery.query, secWebSocketKey = key, headers = lowered))
}

/// Whether a browser upgrade request from `origin` may proceed, per the
/// cross-site WebSocket hijacking defence (#7243).  Browsers attach cookies
/// to a cross-site WebSocket handshake and the same-origin policy does not
/// apply to it, so the server has to check `Origin` itself:
///
/// - no `Origin` header (`origin` is empty): allowed, because non-browser
///   clients do not send one and a browser always does;
/// - `allowedOrigins` contains `"*"`: allowed (an explicit opt-out);
/// - `origin` equals an entry of `allowedOrigins`, ignoring ASCII case;
/// - otherwise the origin's host (and port) must equal the `Host` header:
///   the same-origin default.
@stable(since = "0.2")
pub func originAllowed(origin: in String, host: in String, allowedOrigins: in slice[String]): Bool {
  originAllowedFor(origin, host, allowedOrigins, [])
}

/// `originAllowed`, also allowing an origin on the same host as the `Host`
/// header whose port is one of `sameHostPorts`: a page served by the same
/// application on a sibling port, such as an HTTP listener next to a
/// separate WebSocket listener.  The host must still match exactly, so a
/// page on another site is refused as before.
@stable(since = "0.2")
pub func originAllowedFor(
  origin: in String,
  host: in String,
  allowedOrigins: in slice[String],
  sameHostPorts: in slice[Int],
): Bool {
  if origin.length == 0 {
    return true
  }
  val lowered = toLower(origin)
  for allowed in allowedOrigins {
    if allowed == "*" or toLower(allowed) == lowered {
      return true
    }
  }
  if host.length == 0 {
    return false
  }
  val authority = toLower(originAuthority(origin))
  if authority == toLower(host) {
    return true
  }
  if sameHostPorts.length == 0 or authority.length == 0 {
    return false
  }
  if authorityHost(authority) != authorityHost(toLower(host)) {
    return false
  }
  val port = authorityPort(authority, originScheme(lowered))
  for p in sameHostPorts {
    if p == port {
      return true
    }
  }
  false
}

// The scheme of a serialized origin (`http` in `http://host:8080`).
func originScheme(origin: in String): String {
  match indexOf(origin, "://") {
    case Some(i) -> substring(origin, 0, i)
    case None -> ""
  }
}

// The host of a `host[:port]` authority, including the brackets of an IPv6
// literal (`[::1]:8080` -> `[::1]`).
func authorityHost(authority: in String): String {
  if startsWith(authority, "[") {
    return match indexOf(authority, "]") {
      case Some(close) -> substring(authority, 0, close + 1)
      case None -> authority
    }
  }
  match indexOf(authority, ":") {
    case Some(colon) -> substring(authority, 0, colon)
    case None -> authority
  }
}

// The port of a `host[:port]` authority; the scheme's default when absent,
// and -1 when it is not a number.
func authorityPort(authority: in String, scheme: in String): Int {
  val afterHost = substring(authority, authorityHost(authority).length)
  if afterHost.length == 0 {
    return if scheme == "https" { 443 } else { 80 }
  }
  if not startsWith(afterHost, ":") {
    return -1
  }
  match parseOptInt(substring(afterHost, 1)) {
    case Some(n) -> n
    case None -> -1
  }
}

// The `host[:port]` part of a serialized origin (`scheme://host[:port]`), or
// "" when it has no scheme.  A default port is not appended, matching how a
// browser writes the `Host` header for the same URL.
func originAuthority(origin: in String): String {
  match indexOf(origin, "://") {
    case None -> ""
    case Some(i) -> {
      val rest = substring(origin, i + 3)
      match indexOf(rest, "/") {
        case Some(slash) -> substring(rest, 0, slash)
        case None -> rest
      }
    }
  }
}

/// `originAllowed` applied to a parsed request's `Origin` and `Host` headers.
@stable(since = "0.2")
pub func requestOriginAllowed(request: in HandshakeRequest, allowedOrigins: in slice[String]): Bool {
  requestOriginAllowedFor(request, allowedOrigins, [])
}

/// `originAllowedFor` applied to a parsed request's `Origin` and `Host` headers.
@stable(since = "0.2")
pub func requestOriginAllowedFor(
  request: in HandshakeRequest,
  allowedOrigins: in slice[String],
  sameHostPorts: in slice[Int],
): Bool {
  val origin = match mapGet(request.headers, "origin") { case Some(o) -> o; case None -> "" }
  val host = match mapGet(request.headers, "host") { case Some(h) -> h; case None -> "" }
  originAllowedFor(origin, host, allowedOrigins, sameHostPorts)
}

//! Grpc.Server — the gRPC server: HTTP/2 over `Std.TcpHost` and the stdlib's
//! sans-IO `Std.HttpEngine.H2Conn`, one pure-Lyric implementation for dotnet
//! and the JVM (docs/72 slice 8, D804; it began as the dotnet-only h2c server of
//! D287). Plaintext h2c (prior knowledge, what a gRPC client speaks to an
//! `http://` address) and TLS with ALPN `h2` (`startServerTls`, the same
//! `Std.Tls.TlsServerConfig` and mTLS policy as `Std.HttpServer`).
//!
//! `Grpc.AspNetCore` and grpc-java register an RPC through classes a Lyric
//! record cannot extend, so the server speaks the gRPC wire format itself
//! (`Grpc.Wire`: 5-byte length-prefixed messages, `grpc-status` /
//! `grpc-message` trailers). It is verified against `Grpc.Net.Client` and
//! grpc-java, implementations it shares no code with.
//!
//! Concurrency (`Std.HttpServerHost`, the per-target seam). One task reads each
//! connection; every call runs its handler on its own task, so a slow handler
//! blocks neither its connection nor others. A connection's HTTP/2 state and
//! socket writes are serialized by a mutex on its `ConnState`. A sender whose
//! flow-control window is empty releases the mutex and polls (2 ms) until the
//! peer opens it, the call is cancelled, or 30 s pass.
//!
//! Requests. One message per call (unary and server streaming), at most 4 MiB
//! after decompression (`ResourceExhausted` beyond, and a gzip body is expanded
//! under that bound, so a decompression bomb is refused before it is built).
//! `grpc-encoding` is `identity` or `gzip`; anything else is `Unimplemented`
//! with `grpc-accept-encoding` listing what is supported. Responses are never
//! compressed.
//!
//! Streamed requests (client streaming and bidirectional, docs/72 slice 9). A
//! call to such a route is dispatched as soon as its headers arrive; its DATA
//! frames go into a per-call inbox, and the handler's `next` takes them out,
//! reassembles messages and (only then) returns the stream's flow-control credit
//! with a WINDOW_UPDATE. So a handler that does not read stalls the client at
//! the 64 KiB stream window, the inbox never holds more than that (empty DATA
//! frames are not queued: they carry no flow control), and a message is bounded
//! at 4 MiB after decompression as for a unary request. The connection window is
//! credited when bytes arrive, so one stalled call never starves the others.
//! When the response ends before the request does, the server sends
//! RST_STREAM(NO_ERROR) after the trailers (RFC 9113 section 8.1) so the client
//! stops sending.
//!
//! Deadlines. A `grpc-timeout` is enforced: when it passes before the handler
//! has answered, the call ends with `DeadlineExceeded` at once, the handler's
//! later result is dropped, and a streaming handler's `emit` starts returning
//! `false`. A unary handler cannot be interrupted, so it runs to completion in
//! the background. The handler sees the time left at dispatch as a `grpc-timeout`
//! metadata entry (`Grpc.requestTimeoutMs`).
//!
//! Handler panics end the call with `Internal` and no detail (the message may
//! carry server internals); the connection and the server go on.
//!
//! No reflection (`reflectionEnabled = true` panics).
@io
package Grpc.Server

import Grpc.Types
import Grpc.Wire
import Std.Core
import Std.Console
import Std.Collections
import Std.String as Str
import Std.Time
import Std.Tls
import Std.TcpHost
import Std.HttpServerHost
import Std.HttpEngine
import Std.HttpEngine.H2Conn as H2
import Std.HttpEngine.H2Frame

val maxRequestBytes: Int = 4194304

val sendWindowWaitMs: Long = 30000i64

val handshakeTimeoutMs: Int = 10000

/// What the server decodes: `grpc-accept-encoding` on an `Unimplemented`.
val supportedEncodings: String = "identity,gzip"

/// One call: the request as it arrives, and the flags the handler and deadline
/// tasks share. `responded` and `headersSent` are only touched under the
/// connection's mutex, so the handler task and the deadline task cannot both
/// end the call.
ref record Call {
  streamId: Int
  path: String
  metadata: List[GrpcMetadataEntry]
  encoding: String
  reader: MessageReader
  timeoutText: String
  timeoutBad: Bool
  var contentTypeOk: Bool
  var tooLarge: Bool
  var cancelled: Bool
  var headersSent: Bool
  var responded: Bool
  var finished: Bool
  // Set under the connection mutex when the call is handed to a `runCall`
  // task, which then owns removing it; a call reset before that is dropped by
  // `dropUndispatched`.
  var dispatched: Bool
  deadlineAt: Long
  // Streamed requests: the route reads through `next` (see `nextRequest`).
  // `inbox`, `inboxHead`, `inboxEnded` are guarded by the connection mutex;
  // `signal` holds a credit per event that could unblock `next` (extra credits
  // are harmless, `next` re-checks).
  streaming: Bool
  signal: Semaphore
  inbox: List[Chunk]
  var inboxHead: Int
  var inboxEnded: Bool
  var deadlineHit: Bool
  // Posted once by `runCall` when the call is over, so `watchDeadline` wakes
  // at once instead of polling. Separate from `signal`, which `next` consumes.
  ended: Semaphore
  // Credited when a send window may have opened or the call was ended, for a
  // `sendData` waiting on flow control; extra credits are harmless.
  sendWake: Semaphore
  // Tasks that still use `signal` and `ended`: `runCall`, plus `watchDeadline`
  // when one was started. Guarded by the connection mutex; whoever drops it to
  // zero (`releaseCall`) destroys both semaphores, which native allocates.
  var holders: Int
  var reqError: Option[GrpcStatus]
}

/// One DATA frame of a streamed request, held until the handler takes it.
ref record Chunk {
  data: slice[Byte]
  wireLength: Int
  last: Bool
}

ref record ConnState {
  id: Int
  conn: Conn
  h2: H2.H2Connection
  guard: Mutex
  calls: List[Call]
  registry: ServiceRegistry
  var active: Int
  var open: Bool
}

ref record ServerState {
  listener: Listener
  registry: ServiceRegistry
  guard: Mutex
  tls: Option[ServerTls]
  maxIdleMs: Int
  port: Int
  conns: List[ConnState]
  var stopping: Bool
  var stopped: Bool
  var inflight: Int
  var nextConnId: Int
  // Posted when the first `stopServer` has finished, for a concurrent second
  // caller to wait on (each waiter passes the credit on).
  stopDone: Semaphore
  // Credited when a call ends or a connection is forgotten, for `stopServer`
  // waiting for either count to reach zero. Never destroyed: a task that
  // outlives an abandoned connection may still post to it.
  quiet: Semaphore
}

ref record ServerTable {
  guard: Mutex
  // A slot is emptied once its server has stopped, so the table does not keep
  // every stopped server alive; handle ids are never reused.
  items: List[Option[ServerState]]
}

val serverTable: ServerTable = ServerTable(guard = newMutex(), items = newList())

// ─── Small helpers ────────────────────────────────────────────────────────────
func headerValue(headers: in List[HeaderField], name: in String): String {
  for h in headers {
    if h.name == name {
      return h.value
    }
  }
  ""
}

func isReservedHeader(name: in String): Bool {
  Str.startsWith(name, ":") or name == "content-type" or name == "te" or name == "user-agent" or
    Str.startsWith(name, "grpc-") or
    Str.endsWith(name, "-bin")
}

func requestMetadata(headers: in List[HeaderField]): List[GrpcMetadataEntry] {
  val entries: List[GrpcMetadataEntry] = newList()
  for h in headers {
    if not isReservedHeader(h.name) {
      entries.add(GrpcMetadataEntry(key = h.name, value = h.value))
    }
  }
  entries
}

/// `grpc-message` as an HTTP/2 field value: percent-encoded, and with any
/// leading or trailing space escaped too (HTTP/2 forbids both in a value).
func messageField(message: in String): String {
  var encoded = Types.encodeGrpcMessage(message)
  if Str.startsWith(encoded, " ") {
    encoded = "%20" + Str.substring(encoded, 1)
  }
  if Str.endsWith(encoded, " ") {
    encoded = Str.substring(encoded, 0, encoded.length - 1) + "%20"
  }
  encoded
}

func statusFields(status: in GrpcStatus): List[HeaderField] {
  val fields: List[HeaderField] = newList()
  fields.add(HeaderField(name = "grpc-status", value = Types.statusCodeToInt(status.code).toString()))
  if status.message.length > 0 {
    fields.add(HeaderField(name = "grpc-message", value = messageField(status.message)))
  }
  fields
}

func okStatus(): GrpcStatus {
  GrpcStatus(code = GrpcStatusCode.Ok, message = "")
}

func failure(code: in GrpcStatusCode, message: in String): GrpcStatus {
  GrpcStatus(code = code, message = message)
}

func minInt(a: in Int, b: in Int): Int {
  if a < b {
    a
  } else {
    b
  }
}

// ─── Wire output (each takes the connection mutex) ────────────────────────────
func writeLocked(cs: in ConnState, bytes: in slice[Byte]): Unit {
  if bytes.length > 0 and cs.open {
    match hostWrite(cs.conn, bytes) {
      case Std.Core.Ok(_) -> ()
      case Std.Core.Err(_) -> {
        cs.open = false
      }
    }
  }
}

func initialHeaders(): List[HeaderField] {
  val hs: List[HeaderField] = newList()
  hs.add(HeaderField(name = ":status", value = "200"))
  hs.add(HeaderField(name = "content-type", value = "application/grpc"))
  hs
}

/// Send the response HEADERS once. `false` when the call has already been
/// ended (a deadline, a cancellation) or the connection is gone.
func ensureHeaders(cs: in ConnState, call: in Call): Bool {
  lock(cs.guard)
  defer {
    unlock(cs.guard)
  }
  if call.responded or not cs.open {
    return false
  }
  if call.headersSent {
    return true
  }
  match H2.encodeResponseHeaders(cs.h2, call.streamId, initialHeaders(), false) {
    case Std.Core.Ok(bytes) -> {
      writeLocked(cs, bytes)
      call.headersSent = cs.open
      cs.open
    }
    case Std.Core.Err(_) -> false
  }
}

/// End the call with `status` (and `extra` fields on a trailers-only answer).
/// The first caller wins: `false` when the call had already been ended.
func finishCall(cs: in ConnState, call: in Call, status: in GrpcStatus, extra: in List[HeaderField]): Bool {
  lock(cs.guard)
  defer {
    unlock(cs.guard)
  }
  if call.responded or not cs.open {
    return false
  }
  call.responded = true
  semPost(call.signal)
  semPost(call.sendWake)
  if call.headersSent {
    match H2.encodeResponseTrailers(cs.h2, call.streamId, statusFields(status)) {
      case Std.Core.Ok(bytes) -> writeLocked(cs, bytes)
      case Std.Core.Err(_) -> ()
    }
  } else {
    val hs = initialHeaders()
    for f in statusFields(status) {
      hs.add(f)
    }
    for f in extra {
      hs.add(f)
    }
    match H2.encodeResponseHeaders(cs.h2, call.streamId, hs, true) {
      case Std.Core.Ok(bytes) -> writeLocked(cs, bytes)
      case Std.Core.Err(_) -> ()
    }
  }
  if call.streaming and not call.inboxEnded {
    writeLocked(cs, H2.sendRstStream(cs.h2, call.streamId, H2NoError))
  }
  true
}

func finishWith(cs: in ConnState, call: in Call, status: in GrpcStatus): Unit {
  val none: List[HeaderField] = newList()
  val _ = finishCall(cs, call, status, none)
}

func rejectContentType(cs: in ConnState, call: in Call): Unit {
  lock(cs.guard)
  defer {
    unlock(cs.guard)
  }
  if call.responded or not cs.open {
    return
  }
  call.responded = true
  val hs: List[HeaderField] = newList()
  hs.add(HeaderField(name = ":status", value = "415"))
  match H2.encodeResponseHeaders(cs.h2, call.streamId, hs, true) {
    case Std.Core.Ok(bytes) -> writeLocked(cs, bytes)
    case Std.Core.Err(_) -> ()
  }
}

/// Frame `data` onto the stream in window-sized DATA frames, waiting for the
/// peer's WINDOW_UPDATEs when its window is empty.
func sendData(cs: in ConnState, call: in Call, data: in slice[Byte]): Bool {
  var offset = 0
  val giveUpAt = Std.Time.nowEpochMillis() + sendWindowWaitMs
  while offset < data.length {
    if call.cancelled or not cs.open {
      return false
    }
    var progressed = false
    lock(cs.guard)
    if call.responded {
      unlock(cs.guard)
      return false
    }
    val room = H2.maxSendableOnStream(cs.h2, call.streamId)
    val frame = minInt(room, H2.peerMaxFrameSize(cs.h2))
    val chunk = minInt(frame, data.length - offset)
    if chunk > 0 {
      match H2.sendData(cs.h2, call.streamId, data.slice(offset, offset + chunk), false) {
        case Std.Core.Ok(bytes) -> {
          writeLocked(cs, bytes)
          offset = offset + chunk
          progressed = true
        }
        case Std.Core.Err(_) -> {
          call.cancelled = true
        }
      }
    }
    unlock(cs.guard)
    if not progressed {
      val left = giveUpAt - Std.Time.nowEpochMillis()
      if left <= 0i64 {
        return false
      }
      val _ = semWaitFor(call.sendWake, if left < 60000i64 { left.toInt() } else { 60000 })
    }
  }
  true
}

func sendMessage(cs: in ConnState, call: in Call, message: in slice[Byte]): Bool {
  ensureHeaders(cs, call) and sendData(cs, call, Wire.frameMessage(message, false))
}

// ─── Running a call ───────────────────────────────────────────────────────────
record MethodPath {
  service: String
  method: String
}

func splitPath(path: in String): Option[MethodPath] {
  if not Str.startsWith(path, "/") {
    return None
  }
  val rest = Str.substring(path, 1)
  val slash = Str.indexOfRaw(rest, "/")
  if slash <= 0 or slash == rest.length - 1 {
    return None
  }
  Some(value = MethodPath(service = Str.substring(rest, 0, slash), method = Str.substring(rest, slash + 1)))
}

/// The metadata a handler receives: the request's custom headers, plus a
/// `grpc-timeout` entry with the time left at dispatch when the call has a
/// deadline.
func handlerMetadata(call: in Call, leftMs: in Long): slice[GrpcMetadataEntry] {
  val entries: List[GrpcMetadataEntry] = newList()
  for m in call.metadata {
    entries.add(m)
  }
  if call.timeoutText != "" {
    val clamped = if leftMs > 2147483647i64 { 2147483647i64 } else { leftMs }
    entries.add(GrpcMetadataEntry(key = "grpc-timeout", value = Wire.encodeTimeout(clamped.toInt())))
  }
  entries.toArray()
}

func runUnary(
  cs: in ConnState,
  call: in Call,
  handle: in (slice[Byte], slice[GrpcMetadataEntry]) -> Result[slice[Byte], GrpcStatus],
  request: in slice[Byte],
  meta: in slice[GrpcMetadataEntry],
): Unit {
  match handle(request, meta) {
    case Std.Core.Ok(response) -> {
      if sendMessage(cs, call, response) {
        finishWith(cs, call, okStatus())
      }
    }
    case Std.Core.Err(status) -> finishWith(cs, call, status)
  }
}

func runStreaming(
  cs: in ConnState,
  call: in Call,
  handle: in (slice[Byte], slice[GrpcMetadataEntry], (slice[Byte]) -> Bool) -> Result[Unit, GrpcStatus],
  request: in slice[Byte],
  meta: in slice[GrpcMetadataEntry],
): Unit {
  val emit = { m: slice[Byte] -> if call.cancelled or not cs.open { false } else { sendMessage(cs, call, m) } }
  match handle(request, meta, emit) {
    case Std.Core.Ok(_) -> {
      if ensureHeaders(cs, call) {
        finishWith(cs, call, okStatus())
      }
    }
    case Std.Core.Err(status) -> finishWith(cs, call, status)
  }
}

func failRequest(call: in Call, status: in GrpcStatus): Result[Option[slice[Byte]], GrpcStatus] {
  call.reqError = Some(value = status)
  Std.Core.Err(status)
}

/// A fresh copy of `bytes`. On the JVM a decompressed message is a primitive
/// `byte[]` that a handler's pattern-bound `slice[Byte]` cannot take (the
/// checker's `[B` versus `Object[]` cast fails at run time); copying yields the
/// representation `readerPoll` produces (a compiler bug, #9398, since fixed:
/// with the fix the copy can go).
func rebuilt(bytes: in slice[Byte]): slice[Byte] {
  val acc: List[Byte] = newListWithCapacity(bytes.length)
  var i = 0
  while i < bytes.length {
    acc.add(bytes[i])
    i = i + 1
  }
  acc.toArray()
}

/// The handler's `next`: the next request message of a streamed request,
/// `Ok(None)` once the client half-closed after the last one, or the error that
/// ends reading (sticky: it repeats). Blocks on the call's semaphore while the
/// inbox is empty; every event that can end the wait (data, END_STREAM, a
/// reset, the deadline, the connection closing, the call being answered) posts it.
func nextRequest(cs: in ConnState, call: in Call): Result[Option[slice[Byte]], GrpcStatus] {
  while true {
    match call.reqError {
      case Some(st) -> return Std.Core.Err(st)
      case None -> ()
    }
    match readerPoll(call.reader) {
      case WireMessage(compressed, payload) -> {
        val message: Result[slice[Byte], GrpcStatus] = if compressed {
          Wire.decompressMessage(call.encoding, payload, maxRequestBytes)
        } else {
          Std.Core.Ok(payload)
        }
        match message {
          case Std.Core.Ok(bytes) -> return Std.Core.Ok(Some(value = rebuilt(bytes)))
          case Std.Core.Err(st) -> return failRequest(call, st)
        }
      }
      case WireTooLarge(_) -> return failRequest(call, failure(GrpcStatusCode.ResourceExhausted, "request message is larger than 4 MiB"))
      case WireBadFlag(flag) -> return failRequest(
        call,
        failure(GrpcStatusCode.Internal, "malformed message prefix: compressed flag " + flag.toString())
      )
      case WireNeedMore -> ()
    }
    lock(cs.guard)
    if call.inboxHead < call.inbox.count {
      val chunk: Chunk = call.inbox[call.inboxHead]
      call.inboxHead = call.inboxHead + 1
      if call.inboxHead == call.inbox.count {
        call.inbox.clear()
        call.inboxHead = 0
      }
      readerFeed(call.reader, chunk.data)
      if chunk.wireLength > 0 and not chunk.last and cs.open and not call.responded {
        writeLocked(cs, H2.grantStreamWindow(cs.h2, call.streamId, chunk.wireLength))
      }
      unlock(cs.guard)
    } else {
      val ended = call.inboxEnded
      val over = call.cancelled or call.responded
      unlock(cs.guard)
      if ended {
        if readerBuffered(call.reader) > 0 {
          return failRequest(call, failure(GrpcStatusCode.Internal, "the request ended in the middle of a message"))
        }
        return Std.Core.Ok(None)
      }
      if over {
        if call.deadlineHit {
          return failRequest(call, failure(GrpcStatusCode.DeadlineExceeded, "deadline exceeded"))
        }
        return failRequest(call, failure(GrpcStatusCode.Cancelled, "the call was cancelled"))
      }
      semWait(call.signal)
    }
  }
  Std.Core.Ok(None)
}

func runClientStreaming(
  cs: in ConnState,
  call: in Call,
  handle: in (() -> Result[Option[slice[Byte]], GrpcStatus], slice[GrpcMetadataEntry]) -> Result[slice[Byte], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
): Unit {
  val next = { -> nextRequest(cs, call) }
  match handle(next, meta) {
    case Std.Core.Ok(response) -> {
      if sendMessage(cs, call, response) {
        finishWith(cs, call, okStatus())
      }
    }
    case Std.Core.Err(status) -> finishWith(cs, call, status)
  }
}

func runBidi(
  cs: in ConnState,
  call: in Call,
  handle: in (() -> Result[Option[slice[Byte]], GrpcStatus], slice[GrpcMetadataEntry], (slice[Byte]) -> Bool) -> Result[Unit, GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
): Unit {
  val next = { -> nextRequest(cs, call) }
  val emit = { m: slice[Byte] -> if call.cancelled or not cs.open { false } else { sendMessage(cs, call, m) } }
  match handle(next, meta, emit) {
    case Std.Core.Ok(_) -> {
      if ensureHeaders(cs, call) {
        finishWith(cs, call, okStatus())
      }
    }
    case Std.Core.Err(status) -> finishWith(cs, call, status)
  }
}

/// Ends the call with `DeadlineExceeded` when its deadline passes before the
/// handler has answered, and cancels it so a streaming handler stops emitting.
func watchDeadline(cs: in ConnState, call: in Call): Unit {
  defer {
    releaseCall(cs, call)
  }
  while not call.finished {
    val left = call.deadlineAt - Std.Time.nowEpochMillis()
    if left <= 0i64 {
      val none: List[HeaderField] = newList()
      call.deadlineHit = true
      if finishCall(cs, call, failure(GrpcStatusCode.DeadlineExceeded, "deadline exceeded"), none) {
        call.cancelled = true
      }
      semPost(call.signal)
      return
    }
    val _ = semWaitFor(call.ended, if left < 60000i64 { left.toInt() } else { 60000 })
  }
}

/// Drop one hold on the call's semaphores and destroy them when it was the
/// last. The call must already be out of `cs.calls`, so nothing posts to them
/// any more (every poster takes the connection mutex and finds calls there).
func releaseCall(cs: in ConnState, call: in Call): Unit {
  lock(cs.guard)
  call.holders = call.holders - 1
  val last = call.holders == 0
  unlock(cs.guard)
  if last {
    releaseSem(call.signal)
    releaseSem(call.ended)
    releaseSem(call.sendWake)
  }
}

func dispatch(cs: in ConnState, call: in Call, handler: in GrpcHandler, request: in slice[Byte]): Unit {
  var meta = handlerMetadata(call, 1i64)
  if call.timeoutText != "" {
    val left = call.deadlineAt - Std.Time.nowEpochMillis()
    if left < 1i64 {
      finishWith(cs, call, failure(GrpcStatusCode.DeadlineExceeded, "deadline exceeded"))
      return
    }
    meta = handlerMetadata(call, left)
    lock(cs.guard)
    call.holders = call.holders + 1
    unlock(cs.guard)
    startTask({ -> watchDeadline(cs, call) })
  }
  match handler {
    case GrpcHandler.Unary(handle) -> runUnary(cs, call, handle, request, meta)
    case GrpcHandler.ServerStreaming(handle) -> runStreaming(cs, call, handle, request, meta)
    case GrpcHandler.ClientStreaming(handle) -> runClientStreaming(cs, call, handle, meta)
    case GrpcHandler.Bidi(handle) -> runBidi(cs, call, handle, meta)
  }
}

func encodingSupported(encoding: in String): Bool {
  val e = Str.toLower(encoding)
  e == "" or e == "identity" or e == "gzip" or e == "x-gzip"
}

/// The one request message of a call, decompressed, or the status that ends it.
func requestMessage(call: in Call): Result[slice[Byte], GrpcStatus] {
  match readerPoll(call.reader) {
    case WireMessage(compressed, payload) -> {
      match readerPoll(call.reader) {
        case WireNeedMore -> ()
        case _ -> return Std.Core.Err(failure(GrpcStatusCode.InvalidArgument, "expected exactly one request message"))
      }
      if readerBuffered(call.reader) > 0 {
        return Std.Core.Err(failure(GrpcStatusCode.InvalidArgument, "expected exactly one request message"))
      }
      if compressed {
        Wire.decompressMessage(call.encoding, payload, maxRequestBytes)
      } else {
        Std.Core.Ok(payload)
      }
    }
    case WireNeedMore -> Std.Core.Err(failure(GrpcStatusCode.InvalidArgument, "expected exactly one request message"))
    case WireTooLarge(_) -> Std.Core.Err(
      failure(GrpcStatusCode.ResourceExhausted, "request message is larger than 4 MiB")
    )
    case WireBadFlag(flag) -> Std.Core.Err(
      failure(
        GrpcStatusCode.Internal,
        "malformed message prefix: compressed flag " + flag.toString()
      )
    )
  }
}

func execute(server: in ServerState, cs: in ConnState, call: in Call): Unit {
  if not call.contentTypeOk {
    rejectContentType(cs, call)
    return
  }
  if server.stopping {
    finishWith(cs, call, failure(GrpcStatusCode.Unavailable, "server is shutting down"))
    return
  }
  if call.timeoutBad {
    finishWith(cs, call, failure(GrpcStatusCode.Internal, "malformed grpc-timeout '" + call.timeoutText + "'"))
    return
  }
  if not encodingSupported(call.encoding) {
    val accept: List[HeaderField] = newList()
    accept.add(HeaderField(name = "grpc-accept-encoding", value = supportedEncodings))
    val _ = finishCall(
      cs,
      call,
      failure(
        GrpcStatusCode.Unimplemented,
        "unsupported grpc-encoding '" + call.encoding + "' (supported: " + supportedEncodings + ")"
      ),
      accept
    )
    return
  }
  if call.tooLarge {
    finishWith(cs, call, failure(GrpcStatusCode.ResourceExhausted, "request message is larger than 4 MiB"))
    return
  }
  val route = match splitPath(call.path) {
    case Some(parts) -> Types.findRoute(server.registry, parts.service, parts.method)
    case None -> None
  }
  match route {
    case None -> finishWith(cs, call, failure(GrpcStatusCode.Unimplemented, "unknown method " + call.path))
    case Some(r) -> {
      if call.streaming {
        val none: slice[Byte] = []
        dispatch(cs, call, r.handler, none)
      } else {
        match requestMessage(call) {
          case Std.Core.Err(status) -> finishWith(cs, call, status)
          case Std.Core.Ok(request) -> dispatch(cs, call, r.handler, request)
        }
      }
    }
  }
}

func removeCall(cs: in ConnState, call: in Call): Unit {
  lock(cs.guard)
  defer {
    unlock(cs.guard)
  }
  var i = 0
  while i < cs.calls.count {
    val c: Call = cs.calls[i]
    if c.streamId == call.streamId {
      cs.calls.removeAt(i)
      break
    }
    i = i + 1
  }
  cs.active = cs.active - 1
}

func runCall(server: in ServerState, cs: in ConnState, call: in Call): Unit {
  lock(server.guard)
  server.inflight = server.inflight + 1
  unlock(server.guard)
  defer {
    call.finished = true
    semPost(call.ended)
    lock(server.guard)
    server.inflight = server.inflight - 1
    unlock(server.guard)
    semPost(server.quiet)
    removeCall(cs, call)
    releaseCall(cs, call)
  }
  runGuarded(
    { -> execute(server, cs, call) },
    { _ ->
      // A handler panic reaches the client as INTERNAL with no detail: the
      // message may carry server internals.
      runGuarded({ -> finishWith(cs, call, failure(GrpcStatusCode.Internal, "handler panicked")) }, { _ -> () })
    }
  )
}

// ─── Reading a connection ─────────────────────────────────────────────────────
func findCall(cs: in ConnState, streamId: in Int): Option[Call] {
  for c in cs.calls {
    if c.streamId == streamId {
      return Some(value = c)
    }
  }
  None
}

func creditWindows(cs: in ConnState, streamId: in Int, wireLength: in Int, endStream: in Bool): Unit {
  if wireLength > 0 {
    writeLocked(cs, H2.grantConnectionWindow(cs.h2, wireLength))
    if not endStream {
      writeLocked(cs, H2.grantStreamWindow(cs.h2, streamId, wireLength))
    }
  }
}

func onHeaders(
  cs: in ConnState,
  streamId: in Int,
  headers: in List[HeaderField],
  endStream: in Bool,
  ready: in List[Call],
): Unit {
  match findCall(cs, streamId) {
    case Some(_) -> ()
    case None -> {
      val timeoutText = headerValue(headers, "grpc-timeout")
      var timeoutMs = 0i64
      var timeoutBad = false
      if timeoutText != "" {
        match Wire.parseTimeout(timeoutText) {
          case Some(ms) -> {
            timeoutMs = ms
          }
          case None -> {
            timeoutBad = true
          }
        }
      }
      val path = headerValue(headers, ":path")
      val call = Call(
        streamId = streamId,
        path = path,
        metadata = requestMetadata(headers),
        encoding = headerValue(headers, "grpc-encoding"),
        reader = newMessageReader(maxRequestBytes),
        timeoutText = timeoutText,
        timeoutBad = timeoutBad,
        contentTypeOk = Wire.isGrpcContentType(headerValue(headers, "content-type")),
        tooLarge = false,
        cancelled = false,
        headersSent = false,
        responded = false,
        finished = false,
        dispatched = false,
        deadlineAt = Std.Time.nowEpochMillis() + timeoutMs,
        streaming = streamsRequest(cs.registry, path),
        signal = newSem(0),
        inbox = newList(),
        inboxHead = 0,
        inboxEnded = endStream,
        deadlineHit = false,
        ended = newSem(0),
        sendWake = newSem(0),
        holders = 1,
        reqError = None
      )
      cs.calls.add(call)
      if endStream or call.streaming {
        call.dispatched = true
        cs.active = cs.active + 1
        ready.add(call)
      }
    }
  }
}

func onData(
  cs: in ConnState,
  streamId: in Int,
  data: in slice[Byte],
  endStream: in Bool,
  wireLength: in Int,
  ready: in List[Call],
): Unit {
  match findCall(cs, streamId) {
    case Some(call) -> {
      if call.streaming {
        pushChunk(cs, call, data, endStream, wireLength)
        return
      }
    }
    case None -> ()
  }
  creditWindows(cs, streamId, wireLength, endStream)
  match findCall(cs, streamId) {
    case None -> ()
    case Some(call) -> {
      if not call.tooLarge {
        readerFeed(call.reader, data)
        if readerBuffered(call.reader) > maxRequestBytes + 5 {
          call.tooLarge = true
        }
      }
      if endStream {
        call.dispatched = true
        cs.active = cs.active + 1
        ready.add(call)
      }
    }
  }
}

/// Whether `path` names a route whose request is a stream.
func streamsRequest(registry: in ServiceRegistry, path: in String): Bool {
  match splitPath(path) {
    case None -> false
    case Some(parts) -> match Types.findRoute(registry, parts.service, parts.method) {
      case None -> false
      case Some(r) -> match r.handler {
        case GrpcHandler.ClientStreaming(_) -> true
        case GrpcHandler.Bidi(_) -> true
        case _ -> false
      }
    }
  }
}

/// Queue a streamed request's DATA frame for the handler. Only the connection
/// window is credited here; the stream window is credited by `nextRequest`, as
/// the handler takes the bytes. An empty frame that does not end the stream is
/// dropped: it costs no flow control, so queueing it would be unbounded.
func pushChunk(cs: in ConnState, call: in Call, data: in slice[Byte], endStream: in Bool, wireLength: in Int): Unit {
  if wireLength > 0 {
    writeLocked(cs, H2.grantConnectionWindow(cs.h2, wireLength))
  }
  if data.length > 0 or endStream {
    call.inbox.add(Chunk(data = data, wireLength = wireLength, last = endStream))
  }
  if endStream {
    call.inboxEnded = true
  }
  semPost(call.signal)
}

/// Forget a call that never reached `runCall`: its stream was reset before
/// END_STREAM, so nothing else will remove it and its reader would sit in
/// `cs.calls` until the connection closes. Caller holds the connection mutex.
func dropUndispatched(cs: in ConnState, call: in Call): Unit {
  if call.dispatched {
    return
  }
  var i = 0
  while i < cs.calls.count {
    val c: Call = cs.calls[i]
    if c.streamId == call.streamId {
      cs.calls.removeAt(i)
      // No task will run or watch it, and the connection thread (the caller)
      // is its only poster, so the semaphores go now.
      releaseSem(call.signal)
      releaseSem(call.ended)
      releaseSem(call.sendWake)
      break
    }
    i = i + 1
  }
}

func onEvent(cs: in ConnState, ev: in H2.H2Event, ready: in List[Call]): Unit {
  match ev {
    case H2.H2RequestHeaders(streamId, headers, endStream) -> onHeaders(cs, streamId, headers, endStream, ready)
    case H2.H2RequestData(streamId, data, endStream, wireLength) -> onData(
      cs,
      streamId,
      data,
      endStream,
      wireLength,
      ready
    )
    case H2.H2PeerReset(streamId, _) -> {
      match findCall(cs, streamId) {
        case Some(call) -> {
          call.cancelled = true
          semPost(call.signal)
          semPost(call.sendWake)
          dropUndispatched(cs, call)
        }
        case None -> ()
      }
    }
    case H2.H2WindowUpdated(streamId) -> wakeSenders(cs, streamId)
    case H2.H2SettingsReceived(_) -> wakeSenders(cs, 0)
    case _ -> ()
  }
}

/// A send window opened: wake the sender of `streamId`, or every sender when
/// it is the connection window (`0`) or a settings change. Caller holds the
/// connection mutex.
func wakeSenders(cs: in ConnState, streamId: in Int): Unit {
  for c in cs.calls {
    if streamId == 0 or c.streamId == streamId {
      semPost(c.sendWake)
    }
  }
}

/// Feed received bytes to the connection and collect the calls they complete.
func process(cs: in ConnState, bytes: in slice[Byte]): List[Call] {
  val ready: List[Call] = newList()
  lock(cs.guard)
  defer {
    unlock(cs.guard)
  }
  val r = H2.feed(cs.h2, bytes)
  writeLocked(cs, r.outbound)
  if cs.open {
    H2.outboundDrained(cs.h2)
  }
  for ev in r.events {
    onEvent(cs, ev, ready)
  }
  ready
}

func serveConnection(server: in ServerState, conn: in Conn): Unit {
  val h2 = H2.newServerConnection(H2.h2DefaultServerSettings())
  lock(server.guard)
  if server.stopping {
    unlock(server.guard)
    hostClose(conn)
    return
  }
  server.nextConnId = server.nextConnId + 1
  val cs = ConnState(
    id = server.nextConnId,
    conn = conn,
    h2 = h2,
    guard = newMutex(),
    calls = newList(),
    registry = server.registry,
    active = 0,
    open = true
  )
  server.conns.add(cs)
  unlock(server.guard)
  hostSetIoTimeout(conn, server.maxIdleMs)
  lock(cs.guard)
  writeLocked(cs, H2.serverInitialFrame(h2))
  unlock(cs.guard)
  var failures = 0
  while cs.open and not H2.isFailed(h2) {
    match hostRead(conn, 65536) {
      case Std.Core.Err(_) -> {
        // The idle timeout is a read error too; a connection with calls in
        // flight is not idle, so keep it unless the errors repeat.
        failures = failures + 1
        if cs.active == 0 or failures >= 3 {
          cs.open = false
        } else {
          // The same: a backoff before retrying a read that failed, so a
          // connection erroring at once does not spin.
          sleepMillis(20)
        }
      }
      case Std.Core.Ok(bytes) -> {
        failures = 0
        if bytes.length == 0 {
          cs.open = false
        } else {
          for call in process(cs, bytes) {
            startTask({ -> runCall(server, cs, call) })
          }
        }
      }
    }
  }
  lock(cs.guard)
  cs.open = false
  for c in cs.calls {
    c.cancelled = true
    semPost(c.signal)
    semPost(c.sendWake)
  }
  // Calls that never reached `runCall` (their stream was still open when the
  // connection ended) have no task to destroy their semaphores.
  val orphans: List[Call] = newList()
  for c in cs.calls {
    if not c.dispatched {
      orphans.add(c)
    }
  }
  unlock(cs.guard)
  for c in orphans {
    releaseCall(cs, c)
  }
  hostClose(conn)
  forgetConnection(server, cs)
}

/// A finished connection must not stay reachable from the server: it holds the
/// HTTP/2 state, the call list and the socket wrapper.
func forgetConnection(server: in ServerState, cs: in ConnState): Unit {
  lock(server.guard)
  defer {
    unlock(server.guard)
  }
  var i = 0
  while i < server.conns.count {
    val c: ConnState = server.conns[i]
    if c.id == cs.id {
      server.conns.removeAt(i)
      break
    }
    i = i + 1
  }
  semPost(server.quiet)
}

/// Terminate TLS on an accepted socket on this connection's own task, so one
/// slow handshake never holds up the accept loop. A client that did not
/// negotiate `h2` is refused: gRPC needs HTTP/2.
func serveTlsConnection(server: in ServerState, plain: in Conn, tls: in ServerTls): Unit {
  match hostUpgradeServerTlsPrepared(plain, tls, handshakeTimeoutMs) {
    case Std.Core.Err(_) -> hostClose(plain)
    case Std.Core.Ok(conn) -> {
      val alpn = hostAlpn(conn)
      if alpn == "" or alpn == "h2" {
        serveConnection(server, conn)
      } else {
        hostClose(conn)
      }
    }
  }
}

// Two monomorphic accept loops rather than one that branches on an
// `Option[ServerTls]`: `Std.HttpServer` splits its loops the same way, because
// an `Option` over an extern payload threaded through a task closure degrades in
// a multi-package bundle build.
func plainAcceptLoop(server: in ServerState): Unit {
  var running = true
  while running {
    match hostAccept(server.listener) {
      case Std.Core.Ok(conn) -> {
        if server.stopping {
          hostClose(conn)
        } else {
          startTask({ -> serveConnection(server, conn) })
        }
      }
      case Std.Core.Err(_) -> {
        if server.stopping {
          running = false
        } else {
          // A backoff after a failed accept (descriptor exhaustion, say), not a
          // wait for an event: nothing signals that the condition has cleared.
          sleepMillis(50)
        }
      }
    }
  }
}

func tlsAcceptLoop(server: in ServerState, tls: in ServerTls): Unit {
  var running = true
  while running {
    match hostAccept(server.listener) {
      case Std.Core.Ok(conn) -> {
        if server.stopping {
          hostClose(conn)
        } else {
          startTask({ -> serveTlsConnection(server, conn, tls) })
        }
      }
      case Std.Core.Err(_) -> {
        if server.stopping {
          running = false
        } else {
          // A backoff after a failed accept (descriptor exhaustion, say), not a
          // wait for an event: nothing signals that the condition has cleared.
          sleepMillis(50)
        }
      }
    }
  }
}

// ─── Lifecycle ────────────────────────────────────────────────────────────────
func openServer(
  host: in String,
  port: in Int,
  reflectionEnabled: in Bool,
  maxConnectionIdleMs: in Int,
  registry: in ServiceRegistry,
  tls: in Option[ServerTls],
): ServerState {
  if reflectionEnabled {
    panic("gRPC server reflection is not supported: set GrpcServer.reflectionEnabled to false")
  }
  ensureThreadCapacity(defaultMaxConnections())
  match hostListen(host, port) {
    case Std.Core.Err(e) -> panic(
      "gRPC server could not start on " + host + ":" + port.toString() + ": " +
        TcpError.message(e)
    )
    case Std.Core.Ok(listener) -> {
      ServerState(
        listener = listener,
        registry = registry,
        guard = newMutex(),
        tls = tls,
        maxIdleMs = maxConnectionIdleMs,
        port = hostLocalPort(listener),
        conns = newList(),
        stopping = false,
        stopped = false,
        inflight = 0,
        nextConnId = 0,
        stopDone = newSem(0),
        quiet = newSem(0)
      )
    }
  }
}

func prepareTls(tls: in TlsServerConfig): ServerTls {
  match hostPrepareServerTls(tls) {
    case Std.Core.Ok(state) -> state
    case Std.Core.Err(e) -> panic("gRPC server TLS configuration is not usable: " + TcpError.message(e))
  }
}

/// Serve plaintext h2c on the calling thread until the process exits.
pub func serve(
  host: in String,
  port: in Int,
  reflectionEnabled: in Bool,
  maxConnectionIdleMs: in Int,
  registry: in ServiceRegistry,
): Unit {
  val none: Option[ServerTls] = None
  plainAcceptLoop(openServer(host, port, reflectionEnabled, maxConnectionIdleMs, registry, none))
}

/// Serve TLS (ALPN `h2`) on the calling thread until the process exits.
pub func serveTls(
  host: in String,
  port: in Int,
  reflectionEnabled: in Bool,
  maxConnectionIdleMs: in Int,
  registry: in ServiceRegistry,
  tls: in TlsServerConfig,
): Unit {
  val state = prepareTls(tls)
  val some: Option[ServerTls] = Some(value = state)
  tlsAcceptLoop(openServer(host, port, reflectionEnabled, maxConnectionIdleMs, registry, some), state)
}

func register(server: in ServerState): GrpcServerHandle {
  lock(serverTable.guard)
  serverTable.items.add(Some(value = server))
  val id = serverTable.items.count
  unlock(serverTable.guard)
  Types.wrapServerHandle(id)
}

pub func startServer(
  host: in String,
  port: in Int,
  reflectionEnabled: in Bool,
  maxConnectionIdleMs: in Int,
  registry: in ServiceRegistry,
): GrpcServerHandle {
  val none: Option[ServerTls] = None
  val server = openServer(host, port, reflectionEnabled, maxConnectionIdleMs, registry, none)
  startTask({ -> plainAcceptLoop(server) })
  register(server)
}

pub func startServerTls(
  host: in String,
  port: in Int,
  reflectionEnabled: in Bool,
  maxConnectionIdleMs: in Int,
  registry: in ServiceRegistry,
  tls: in TlsServerConfig,
): GrpcServerHandle {
  val state = prepareTls(tls)
  val some: Option[ServerTls] = Some(value = state)
  val server = openServer(host, port, reflectionEnabled, maxConnectionIdleMs, registry, some)
  startTask({ -> tlsAcceptLoop(server, state) })
  register(server)
}

func lookup(handle: in GrpcServerHandle): Option[ServerState] {
  lock(serverTable.guard)
  defer {
    unlock(serverTable.guard)
  }
  val index = Types.serverHandleId(handle) - 1
  if index >= 0 and index < serverTable.items.count {
    serverTable.items[index]
  } else {
    None
  }
}

/// The port the server is bound to; `0` once it has been stopped.
pub func serverPort(handle: in GrpcServerHandle): Int {
  match lookup(handle) {
    case Some(server) -> if server.stopped { 0 } else { server.port }
    case None -> 0
  }
}

func inflightCalls(server: in ServerState): Int {
  lock(server.guard)
  defer {
    unlock(server.guard)
  }
  server.inflight
}

/// The connections the server currently tracks (open ones; a closed
/// connection is forgotten). `0` for an unknown handle.
pub func trackedConnections(handle: in GrpcServerHandle): Int {
  match lookup(handle) {
    case Some(server) -> {
      lock(server.guard)
      defer {
        unlock(server.guard)
      }
      server.conns.count
    }
    case None -> 0
  }
}

/// The calls the server holds state for across its open connections: those
/// being read and those running. `0` for an unknown handle.
pub func openCalls(handle: in GrpcServerHandle): Int {
  match lookup(handle) {
    case Some(server) -> {
      lock(server.guard)
      val conns = server.conns.toArray()
      unlock(server.guard)
      var total = 0
      for cs in conns {
        lock(cs.guard)
        total = total + cs.calls.count
        unlock(cs.guard)
      }
      total
    }
    case None -> 0
  }
}

/// How long to wait on a semaphore before `deadline` (epoch milliseconds),
/// never negative and never more than a minute.
func waitSliceMs(deadline: in Long): Int {
  val left = deadline - Std.Time.nowEpochMillis()
  if left <= 0i64 {
    0
  } else if left < 60000i64 {
    left.toInt()
  } else {
    60000
  }
}

// How long `stopServer` waits for the connection threads it shut down to close
// their descriptors before it reports the server stopped.
val connectionCloseWaitMs: Int = 5000

func openConnections(server: in ServerState): Int {
  lock(server.guard)
  defer {
    unlock(server.guard)
  }
  server.conns.count
}

/// Stop accepting connections and calls, wait up to `drainTimeoutMs` for the
/// calls in flight, then shut every connection down and wait for its thread to close it. A second stop waits
/// for the first to finish, and one after that is a no-op.
pub func stopServer(handle: in GrpcServerHandle, drainTimeoutMs: in Int): Unit {
  match lookup(handle) {
    case None -> ()
    case Some(server) -> {
      lock(server.guard)
      val first = not server.stopping
      server.stopping = true
      unlock(server.guard)
      if not first {
        if semWaitFor(server.stopDone, drainTimeoutMs + connectionCloseWaitMs + 1000) {
          semPost(server.stopDone)
        }
      }
      if first {
        hostStopListener(server.listener)
        lock(server.guard)
        val draining = server.conns.toArray()
        unlock(server.guard)
        for cs in draining {
          // Tell each client to start no new call (RFC 9113 section 6.8) while
          // the calls in flight finish; closing without it reads as a crash.
          lock(cs.guard)
          writeLocked(cs, H2.sendGoAway(cs.h2, H2NoError))
          unlock(cs.guard)
        }
        val giveUpAt = Std.Time.nowEpochMillis() + drainTimeoutMs.toLong()
        while inflightCalls(server) > 0 and Std.Time.nowEpochMillis() < giveUpAt {
          val _ = semWaitFor(server.quiet, waitSliceMs(giveUpAt))
        }
        lock(server.guard)
        val conns = server.conns.toArray()
        unlock(server.guard)
        for cs in conns {
          lock(cs.guard)
          cs.open = false
          unlock(cs.guard)
          // A socket shutdown wakes the connection's blocked read from here;
          // the connection's own thread then ends its calls and closes the
          // descriptor, so it is closed exactly once. Closing it here instead
          // would not interrupt that read on native, and the owner's later
          // close could hit a reused descriptor.
          hostShutdown(cs.conn)
        }
        val closeBy = Std.Time.nowEpochMillis() + connectionCloseWaitMs.toLong()
        while openConnections(server) > 0 and Std.Time.nowEpochMillis() < closeBy {
          val _ = semWaitFor(server.quiet, waitSliceMs(closeBy))
        }
        val stuck = openConnections(server)
        if stuck > 0 {
          Std.Console.error(
            "gRPC server stop: " + stuck.toString() + " connection(s) did not close within " + connectionCloseWaitMs.toString() +
              " ms and are abandoned"
          )
        }
        lock(server.guard)
        server.conns.clear()
        server.stopped = true
        unlock(server.guard)
        match server.tls {
          case Some(state) -> hostReleaseServerTls(state)
          case None -> ()
        }
        lock(serverTable.guard)
        serverTable.items[Types.serverHandleId(handle) - 1] = None
        unlock(serverTable.guard)
        semPost(server.stopDone)
      }
    }
  }
}

//! tests/streaming_tests.l — client-streaming and bidirectional calls, the
//! pure-Lyric client (`Grpc.openCall` and friends) against the pure-Lyric server
//! (`Grpc.addClientStreaming`, `Grpc.addBidiStreaming`), on both targets
//! (docs/72 slice 9, D805).
//!
//! Covered: ordering and content for both directions, messages larger than the
//! flow-control windows in each direction, a handler or a client that stops
//! reading (backpressure, not buffering), half-close in every position, a
//! server that answers before the request ends, cancel, deadlines (the client's
//! and the server's own), handler panics, per-message gzip, the 4 MiB message
//! bound, concurrent calls, shutdown, and that no per-call state is left.
//! Independent peers (grpc-java, `Grpc.Net.Client`) are in
//! `streaming_interop_jvm_tests.l` and `streaming_interop_dotnet_tests.l`.
//!
//! Every wait is bounded: calls carry a deadline and helpers poll with a limit,
//! so a failure shows as a failed assertion, never a hang. Listeners bind
//! port 0.
@test_module
package Grpc.StreamingTests

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Encoding
import Std.HttpServerHost
import Std.HttpEngine
import Std.HttpEngine.H2Client
import Std.Time
import Std.Parse
import Std.Testing
import Grpc
import Grpc.Server
import Grpc.Types
import Grpc.Wire

// ─── Helpers ─────────────────────────────────────────────────────────────────
func repeated(n: in Int, v: in Int): slice[Byte] {
  val acc: List[Byte] = newListWithCapacity(n)
  var i = 0
  while i < n {
    acc.add(((v + i) % 251).toByte())
    i = i + 1
  }
  acc.toArray()
}

func waitFor(ms: in Int, cond: in () -> Bool): Bool {
  var waited = 0
  while waited < ms {
    if cond() {
      return true
    }
    sleepMillis(5)
    waited = waited + 5
  }
  cond()
}

func codeOf(st: in GrpcStatus): Int {
  statusCodeToInt(st.code)
}

func sameBytes(a: in slice[Byte], b: in slice[Byte]): Bool {
  if a.length != b.length {
    return false
  }
  var i = 0
  while i < a.length {
    if a[i] != b[i] {
      return false
    }
    i = i + 1
  }
  true
}

/// What the handlers record, so a test can see what the server did.
ref record Probe {
  var holdMs: Int
  var receivedBytes: Int
  var receivedCount: Int
  var nextDone: Bool
  var nextCode: Int
  var emitted: Int
  var emitFalse: Bool
  var panicked: Bool
}

val probe: Probe = Probe(holdMs = 0, receivedBytes = 0, receivedCount = 0, nextDone = false, nextCode = -2, emitted = 0, emitFalse = false, panicked = false)

func resetProbe(): Unit {
  probe.holdMs = 0
  probe.receivedBytes = 0
  probe.receivedCount = 0
  probe.nextDone = false
  probe.nextCode = -2
  probe.emitted = 0
  probe.emitFalse = false
  probe.panicked = false
}

// ─── Handlers (service `s`) ──────────────────────────────────────────────────
func sum(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  var count = 0
  var total = 0
  var running = true
  while running {
    match next() {
      case Std.Core.Ok(m) -> match m {
        case Some(b) -> {
          count = count + 1
          total = total + b.length
        }
        case None -> {
          running = false
        }
      }
      case Std.Core.Err(st) -> return Std.Core.Err(st)
    }
  }
  Std.Core.Ok(encodeUtf8(count.toString() + ":" + total.toString()))
}

/// Does not read for `probe.holdMs`, then reads to the end, publishing its progress.
func hold(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  sleepMillis(probe.holdMs)
  var running = true
  while running {
    match next() {
      case Std.Core.Ok(m) -> match m {
        case Some(b) -> {
          probe.receivedBytes = probe.receivedBytes + b.length
          probe.receivedCount = probe.receivedCount + 1
        }
        case None -> {
          running = false
        }
      }
      case Std.Core.Err(st) -> return Std.Core.Err(st)
    }
  }
  Std.Core.Ok(encodeUtf8(probe.receivedCount.toString() + ":" + probe.receivedBytes.toString()))
}

func firstOnly(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  match next() {
    case Std.Core.Ok(_) -> Std.Core.Ok(encodeUtf8("got"))
    case Std.Core.Err(st) -> Std.Core.Err(st)
  }
}

func failAfterTwo(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  val _ = next()
  val _ = next()
  Std.Core.Err(Grpc.failedPrecondition("two is enough"))
}

func traceMeta(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  val v = match Grpc.metadataGet(meta, "x-trace") { case Some(t) -> t; case None -> "" }
  Std.Core.Ok(encodeUtf8(v))
}

func echoBidi(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
  emit: in (slice[Byte]) -> Bool,
): Result[Unit, GrpcStatus] {
  var running = true
  while running {
    match next() {
      case Std.Core.Ok(m) -> match m {
        case Some(b) -> {
          if not emit(b) {
            return Std.Core.Ok(())
          }
        }
        case None -> {
          running = false
        }
      }
      case Std.Core.Err(st) -> return Std.Core.Err(st)
    }
  }
  Std.Core.Ok(())
}

/// Answers only after the client half-closed: the server side of a call keeps
/// going once the request ended.
func chat(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
  emit: in (slice[Byte]) -> Bool,
): Result[Unit, GrpcStatus] {
  var count = 0
  var running = true
  while running {
    match next() {
      case Std.Core.Ok(m) -> match m { case Some(_) -> { count = count + 1 }; case None -> { running = false } }
      case Std.Core.Err(st) -> return Std.Core.Err(st)
    }
  }
  var i = 0
  while i < 3 {
    val _ = emit(encodeUtf8("after:" + count.toString() + ":" + i.toString()))
    sleepMillis(20)
    i = i + 1
  }
  Std.Core.Ok(())
}

/// Ignores the request and emits 8 messages of 512 KiB, counting them.
func flood(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
  emit: in (slice[Byte]) -> Bool,
): Result[Unit, GrpcStatus] {
  var i = 0
  while i < 8 {
    if not emit(repeated(524288, i)) {
      probe.emitFalse = true
      return Std.Core.Ok(())
    }
    probe.emitted = probe.emitted + 1
    i = i + 1
  }
  Std.Core.Ok(())
}

/// Blocks in `next`, records how that ended, then checks `emit` has given up.
func idle(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
  emit: in (slice[Byte]) -> Bool,
): Result[Unit, GrpcStatus] {
  var reading = true
  while reading {
    match next() {
      case Std.Core.Ok(m) -> match m { case Some(_) -> (); case None -> { probe.nextCode = -1; reading = false } }
      case Std.Core.Err(st) -> {
        probe.nextCode = codeOf(st)
        reading = false
      }
    }
  }
  probe.emitFalse = not emit(repeated(10, 0))
  probe.nextDone = true
  Std.Core.Ok(())
}

func boomBidi(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus],
  meta: in slice[GrpcMetadataEntry],
  emit: in (slice[Byte]) -> Bool,
): Result[Unit, GrpcStatus] {
  val _ = next()
  probe.panicked = true
  panic("secret stream detail")
}

func unaryEcho(req: in slice[Byte], meta: in slice[GrpcMetadataEntry]): Result[slice[Byte], GrpcStatus] {
  Std.Core.Ok(req)
}

func buildRegistry(): ServiceRegistry {
  var r = Grpc.create()
  r = Grpc.addClientStreaming(r, "s", "Sum", sum)
  r = Grpc.addClientStreaming(r, "s", "Hold", hold)
  r = Grpc.addClientStreaming(r, "s", "FirstOnly", firstOnly)
  r = Grpc.addClientStreaming(r, "s", "FailAfterTwo", failAfterTwo)
  r = Grpc.addClientStreaming(r, "s", "Meta", traceMeta)
  r = Grpc.addBidiStreaming(r, "s", "Echo", echoBidi)
  r = Grpc.addBidiStreaming(r, "s", "Chat", chat)
  r = Grpc.addBidiStreaming(r, "s", "Flood", flood)
  r = Grpc.addBidiStreaming(r, "s", "Idle", idle)
  r = Grpc.addBidiStreaming(r, "s", "Boom", boomBidi)
  r = Grpc.addUnary(r, "s", "Unary", unaryEcho)
  r
}

func startPlain(): GrpcServerHandle {
  resetProbe()
  Grpc.startHandleAt(buildRegistry(), "127.0.0.1", 0)
}

func addressOf(server: in GrpcServerHandle): String {
  "http://127.0.0.1:" + Grpc.serverPort(server).toString()
}

func openOk(server: in GrpcServerHandle): GrpcChannel {
  match Grpc.openChannel(addressOf(server)) {
    case Std.Core.Ok(ch) -> ch
    case Std.Core.Err(m) -> panic("openChannel failed: " + m)
  }
}

/// Call options that cap every call at 30 s, so a test that goes wrong fails
/// instead of hanging.
func bounded(): GrpcCallOptions {
  Grpc.withTimeout(Grpc.defaultOptions(), 30000)
}

func openCallOk(ch: in GrpcChannel, method: in String, o: in GrpcCallOptions): GrpcCall {
  match Grpc.openCall(ch, "s", method, o) {
    case Std.Core.Ok(c) -> c
    case Std.Core.Err(st) -> panic("openCall failed: " + st.message)
  }
}

func sendOk(call: in GrpcCall, payload: in slice[Byte]): Bool {
  match Grpc.sendMessage(call, payload) {
    case Std.Core.Ok(sent) -> sent
    case Std.Core.Err(st) -> panic("sendMessage failed: " + st.message)
  }
}

/// What a read produced: the message length, "END", or "ERR <code> <message>".
func readText(call: in GrpcCall): String {
  match Grpc.receiveMessage(call) {
    case Std.Core.Ok(m) -> match m { case Some(b) -> "MSG " + b.length.toString(); case None -> "END" }
    case Std.Core.Err(st) -> "ERR " + codeOf(st).toString() + " " + st.message
  }
}

func readBytes(call: in GrpcCall): Option[slice[Byte]] {
  match Grpc.receiveMessage(call) {
    case Std.Core.Ok(m) -> m
    case Std.Core.Err(_) -> None
  }
}

func finishText(call: in GrpcCall): String {
  match Grpc.finishClientStream(call) {
    case Std.Core.Ok(b) -> match tryDecodeUtf8(b) { case Some(t) -> t; case None -> "<not utf8>" }
    case Std.Core.Err(st) -> "ERR " + codeOf(st).toString() + " " + st.message
  }
}

func serverIdle(server: in GrpcServerHandle): Bool {
  waitFor(3000, { -> Grpc.Server.openCalls(server) == 0 })
}

/// A sender running on its own thread: `count` messages of `size` bytes, then
/// half-close (when `close`). `sent` counts messages written.
ref record Sender {
  var sent: Int
  var finished: Bool
  var ok: Bool
}

func runSender(call: in GrpcCall, count: in Int, size: in Int, close: in Bool, st: in Sender): Unit {
  startTask(
    { ->
      runGuarded(
        { ->
          var i = 0
          var open = true
          while open and i < count {
            match Grpc.sendMessage(call, repeated(size, i)) {
              case Std.Core.Ok(sent) -> {
                if sent {
                  st.sent = st.sent + 1
                } else {
                  open = false
                }
              }
              case Std.Core.Err(_) -> {
                open = false
              }
            }
            i = i + 1
          }
          st.ok = open
          if close {
            Grpc.halfClose(call)
          }
          st.finished = true
        },
        { _ -> st.ok = false; st.finished = true }
      )
    }
  )
}

// ─── Client streaming ────────────────────────────────────────────────────────
test "client streaming: the server sums what the client streams, and the one response ends the call" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Sum", bounded())
  assertTrue(sendOk(call, repeated(10, 1)), "first")
  assertTrue(sendOk(call, repeated(70000, 2)), "second, larger than the 64 KiB window")
  assertTrue(sendOk(call, repeated(0, 3)), "an empty message is a message")
  assertTrue(sendOk(call, repeated(5, 4)), "fourth")
  assertEqual(finishText(call), "4:70015", "count and total as the handler saw them")
  assertEqual(readText(call), "END", "after the response, the stream is at its end")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "client streaming: a read after closeCall is Cancelled if the call had not ended, END if it had" {
  val server = startPlain()
  val ch = openOk(server)

  val open = openCallOk(ch, "Sum", bounded())
  assertTrue(sendOk(open, repeated(10, 1)), "first")
  Grpc.closeCall(open)
  assertEqual(readText(open), "ERR 1 the stream was closed", "closed before the end")

  val done = openCallOk(ch, "Sum", bounded())
  assertEqual(finishText(done), "0:0", "the call ends on its own")
  Grpc.closeCall(done)
  assertEqual(readText(done), "END", "closed after the end")

  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "client streaming: callClientStreaming sends the messages, half-closes and returns the response" {
  val server = startPlain()
  val ch = openOk(server)
  val requests: slice[slice[Byte]] = [repeated(3, 0), repeated(300000, 1), repeated(7, 2)]
  match Grpc.callClientStreaming(ch, "s", "Sum", requests, bounded()) {
    case Std.Core.Ok(r) -> assertEqual(
      match tryDecodeUtf8(r) { case Some(t) -> t; case None -> "" },
      "3:300010",
      "response"
    )
    case Std.Core.Err(st) -> assertTrue(false, "failed: " + st.message)
  }
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "client streaming: half-closing with nothing sent is an empty request stream" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Sum", bounded())
  Grpc.halfClose(call)
  Grpc.halfClose(call)
  assertEqual(finishText(call), "0:0", "no messages")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "client streaming: request metadata reaches the handler" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Meta", Grpc.withMetadata(bounded(), "x-trace", "abc-123"))
  assertEqual(finishText(call), "abc-123", "x-trace")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "client streaming: messages are gzip-compressed one by one and decoded before the handler sees them" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Sum", Grpc.withCompression(bounded(), GrpcCompression.Gzip))
  assertTrue(sendOk(call, repeated(100000, 0)), "first")
  assertTrue(sendOk(call, repeated(200000, 5)), "second")
  assertEqual(finishText(call), "2:300000", "the handler saw the decompressed sizes")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "client streaming: a message over 4 MiB ends the call with RESOURCE_EXHAUSTED, and sending stops" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Sum", bounded())
  assertTrue(sendOk(call, repeated(1000, 0)), "a small one first")
  val big = repeated(5242880, 1)
  val sent = sendOk(call, big)
  assertFalse(sent, "the server ended the call before the 5 MiB message went out")
  val text = finishText(call)
  assertTrue(Str.startsWith(text, "ERR 8 "), "RESOURCE_EXHAUSTED: " + text)
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "client streaming: a server that answers early stops the sender, and its response is still read" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "FirstOnly", bounded())
  var sentCount = 0
  var open = true
  while open and sentCount < 400 {
    open = sendOk(call, repeated(100000, sentCount))
    if open {
      sentCount = sentCount + 1
    }
  }
  assertFalse(open, "sendMessage reported the call as ended")
  assertTrue(sentCount < 400, "sending stopped well before 40 MB: " + sentCount.toString())
  assertEqual(finishText(call), "got", "the early response")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state (reset after the response)")
  Grpc.stop(server, 1000)
}

test "client streaming: a status the server fails with mid-stream is what the client reads" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "FailAfterTwo", bounded())
  var sentCount = 0
  var open = true
  while open and sentCount < 400 {
    open = sendOk(call, repeated(50000, sentCount))
    if open {
      sentCount = sentCount + 1
    }
  }
  assertFalse(open, "sending stopped")
  assertEqual(finishText(call), "ERR 9 two is enough", "FAILED_PRECONDITION with its message")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

// ─── Bidirectional ───────────────────────────────────────────────────────────
test "bidi: one message out, one back, in turn, then the half-close ends the response" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Echo", bounded())
  var i = 0
  while i < 20 {
    val m = repeated(10 + i, i)
    assertTrue(sendOk(call, m), "send " + i.toString())
    match readBytes(call) {
      case Some(b) -> assertTrue(sameBytes(b, m), "echo " + i.toString())
      case None -> assertTrue(false, "echo " + i.toString() + " missing")
    }
    i = i + 1
  }
  Grpc.halfClose(call)
  assertEqual(readText(call), "END", "clean end after the half-close")
  assertEqual(readText(call), "END", "and again")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "bidi: a sender thread and the reader run together, 4 MB each way, every message in order" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Echo", bounded())
  val st = Sender(sent = 0, finished = false, ok = false)
  runSender(call, 200, 20000, true, st)
  var i = 0
  var intact = true
  var ended = false
  while not ended {
    match Grpc.receiveMessage(call) {
      case Std.Core.Ok(m) -> match m {
        case Some(b) -> {
          if not sameBytes(b, repeated(20000, i)) {
            intact = false
          }
          i = i + 1
        }
        case None -> {
          ended = true
        }
      }
      case Std.Core.Err(e) -> {
        intact = false
        ended = true
      }
    }
  }
  assertEqualInt(i, 200, "messages received")
  assertTrue(intact, "contents and order intact")
  assertTrue(waitFor(3000, { -> st.finished }), "the sender finished")
  assertTrue(st.ok, "the sender was never told the call had ended")
  assertEqualInt(st.sent, 200, "messages sent")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "bidi: messages larger than every flow-control window go both ways intact" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Echo", bounded())
  val big = repeated(3000000, 9)
  val st = Sender(sent = 0, finished = false, ok = false)
  startTask(
    { -> runGuarded({ -> val _ = Grpc.sendMessage(call, big); st.finished = true }, { _ -> st.finished = true }) }
  )
  match readBytes(call) {
    case Some(b) -> {
      assertEqualInt(b.length, 3000000, "length")
      assertTrue(sameBytes(b, big), "bytes")
    }
    case None -> assertTrue(false, "no echo")
  }
  Grpc.halfClose(call)
  assertEqual(readText(call), "END", "end")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "bidi: the server keeps answering after the client half-closed" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Chat", bounded())
  assertTrue(sendOk(call, repeated(5, 0)), "one")
  assertTrue(sendOk(call, repeated(5, 1)), "two")
  Grpc.halfClose(call)
  assertEqual(readText(call), "MSG 9", "after:2:0")
  assertEqual(readText(call), "MSG 9", "after:2:1")
  assertEqual(readText(call), "MSG 9", "after:2:2")
  assertEqual(readText(call), "END", "then the end")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "bidi: a send after half-close, or on a closed call, is a precondition failure, not a silent drop" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Echo", bounded())
  Grpc.halfClose(call)
  match Grpc.sendMessage(call, repeated(3, 0)) {
    case Std.Core.Ok(_) -> assertTrue(false, "send after half-close succeeded")
    case Std.Core.Err(st) -> assertEqualInt(codeOf(st), 9, "FAILED_PRECONDITION")
  }
  assertEqual(readText(call), "END", "the half-closed call ends cleanly")
  Grpc.closeCall(call)
  Grpc.closeCall(call)
  match Grpc.sendMessage(call, repeated(3, 0)) {
    case Std.Core.Ok(_) -> assertTrue(false, "send on a closed call succeeded")
    case Std.Core.Err(st) -> assertEqualInt(codeOf(st), 9, "FAILED_PRECONDITION on a closed call")
  }
  assertEqual(readText(call), "END", "reading a closed call reads end of stream")
  Grpc.closeChannel(ch)
  match Grpc.openCall(ch, "s", "Echo", bounded()) {
    case Std.Core.Ok(_) -> assertTrue(false, "openCall on a closed channel succeeded")
    case Std.Core.Err(st) -> assertEqualInt(codeOf(st), 9, "FAILED_PRECONDITION on a closed channel")
  }
  Grpc.stop(server, 1000)
}

test "bidi: calls to routes of every kind share one channel" {
  val server = startPlain()
  val ch = openOk(server)
  val a = openCallOk(ch, "Echo", bounded())
  val b = openCallOk(ch, "Sum", bounded())
  assertTrue(sendOk(a, repeated(4, 0)), "a")
  assertTrue(sendOk(b, repeated(6, 0)), "b")
  match Grpc.callUnary(ch, "s", "Unary", repeated(9, 0), bounded()) {
    case Std.Core.Ok(r) -> assertEqualInt(r.length, 9, "a unary call on the same connection")
    case Std.Core.Err(st) -> assertTrue(false, "unary: " + st.message)
  }
  assertEqual(readText(a), "MSG 4", "echo")
  assertEqual(finishText(b), "1:6", "sum")
  Grpc.halfClose(a)
  assertEqual(readText(a), "END", "echo end")
  Grpc.closeCall(a)
  Grpc.closeCall(b)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "bidi: eight calls at once on one channel each get their own messages back" {
  val server = startPlain()
  val ch = openOk(server)
  val results: List[Int] = newList()
  val guard = newMutex()
  val done = newSem(0)
  var n = 0
  while n < 8 {
    val k = n
    startTask(
      { ->
        runGuarded(
          { ->
            val call = openCallOk(ch, "Echo", bounded())
            var good = 0
            var i = 0
            while i < 30 {
              val m = repeated(1000 + k, k * 31 + i)
              if sendOk(call, m) {
                match readBytes(call) {
                  case Some(b) -> {
                    if sameBytes(b, m) {
                      good = good + 1
                    }
                  }
                  case None -> ()
                }
              }
              i = i + 1
            }
            Grpc.halfClose(call)
            Grpc.closeCall(call)
            lock(guard)
            results.add(good)
            unlock(guard)
            semPost(done)
          },
          { _ -> semPost(done) }
        )
      }
    )
    n = n + 1
  }
  var waited = 0
  while waited < 8 {
    semWait(done)
    waited = waited + 1
  }
  var perfect = 0
  for g in results {
    if g == 30 {
      perfect = perfect + 1
    }
  }
  assertEqualInt(perfect, 8, "every call echoed all 30 of its messages")
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

// ─── Flow control ────────────────────────────────────────────────────────────
test "flow control: a handler that does not read stalls the sender at the stream window, then everything arrives" {
  val server = startPlain()
  probe.holdMs = 800
  val ch = openOk(server)
  val call = openCallOk(ch, "Hold", bounded())
  val st = Sender(sent = 0, finished = false, ok = false)
  runSender(call, 20, 100000, false, st)
  sleepMillis(400)
  assertTrue(
    st.sent <= 1,
    "while the handler holds, the sender is blocked in its first messages: " + st.sent.toString()
  )
  assertEqualInt(probe.receivedBytes, 0, "nothing was consumed yet")
  assertTrue(waitFor(15000, { -> st.finished }), "the sender got through once the handler read")
  assertEqualInt(st.sent, 20, "every message was sent")
  assertEqual(finishText(call), "20:2000000", "and the handler read them all")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "flow control: a client that does not read stalls the server's emit at the stream window, then everything arrives" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Flood", bounded())
  Grpc.halfClose(call)
  sleepMillis(600)
  assertTrue(
    probe.emitted >= 1 and probe.emitted <= 3,
    "the handler is stalled after the window: " + probe.emitted.toString()
  )
  var i = 0
  var intact = true
  while i < 8 {
    match readBytes(call) {
      case Some(b) -> {
        if not sameBytes(b, repeated(524288, i)) {
          intact = false
        }
      }
      case None -> {
        intact = false
      }
    }
    i = i + 1
  }
  assertTrue(intact, "8 messages of 512 KiB, intact and in order")
  assertEqual(readText(call), "END", "end")
  assertEqualInt(probe.emitted, 8, "the handler emitted all of them")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

// ─── Cancel, deadlines, failure ──────────────────────────────────────────────
test "cancel: cancelCall ends the client's read with CANCELLED and the server's next() with the same" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Idle", bounded())
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  sleepMillis(100)
  Grpc.cancelCall(call)
  assertTrue(Str.startsWith(readText(call), "ERR 1 "), "the client read is CANCELLED")
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertEqualInt(probe.nextCode, 1, "CANCELLED on the server too")
  assertTrue(probe.emitFalse, "and emit says the call is over")
  assertFalse(sendOk(call, repeated(10, 0)), "a send on a cancelled call reports it has ended")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "cancel: a sender blocked on flow control is woken by cancelCall from another thread" {
  val server = startPlain()
  probe.holdMs = 20000
  val ch = openOk(server)
  val call = openCallOk(ch, "Hold", bounded())
  val st = Sender(sent = 0, finished = false, ok = true)
  runSender(call, 50, 100000, false, st)
  sleepMillis(300)
  assertFalse(st.finished, "the sender is blocked")
  Grpc.cancelCall(call)
  assertTrue(waitFor(3000, { -> st.finished }), "the sender returned")
  assertFalse(st.ok, "and was told the call had ended")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 100)
}

test "cancel: closeCall on a running call cancels it for the server" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Idle", bounded())
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  sleepMillis(100)
  Grpc.closeCall(call)
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertEqualInt(probe.nextCode, 1, "CANCELLED")
  Grpc.closeChannel(ch)
  assertTrue(serverIdle(server), "the server holds no call state")
  Grpc.stop(server, 1000)
}

test "deadline: the client's deadline ends a bidi call that is waiting on the server" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Idle", Grpc.withTimeout(Grpc.defaultOptions(), 400))
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  val started = Std.Time.nowEpochMillis()
  val text = readText(call)
  val took = Std.Time.nowEpochMillis() - started
  assertTrue(Str.startsWith(text, "ERR 4 "), "DEADLINE_EXCEEDED: " + text)
  assertTrue(took < 3000i64, "within the deadline plus a poll: " + took.toString() + " ms")
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertTrue(
    probe.nextCode == 4 or probe.nextCode == 1,
    "the server saw DEADLINE_EXCEEDED or the client's cancel: " + probe.nextCode.toString()
  )
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "deadline: the server enforces grpc-timeout on a streamed request by itself, and next() reports it" {
  val server = startPlain()
  val started = Std.Time.nowEpochMillis()
  var grpcStatus = ""
  match h2Connect(H2Plain(host = "127.0.0.1", port = Grpc.serverPort(server)), h2ClientDefaults()) {
    case Std.Core.Err(e) -> assertTrue(false, "connect: " + H2DialError.message(e))
    case Std.Core.Ok(conn) -> {
      val hs: List[HeaderField] = newList()
      hs.add(HeaderField(name = ":method", value = "POST"))
      hs.add(HeaderField(name = ":scheme", value = "http"))
      hs.add(HeaderField(name = ":path", value = "/s/Idle"))
      hs.add(HeaderField(name = ":authority", value = "127.0.0.1"))
      hs.add(HeaderField(name = "content-type", value = "application/grpc"))
      hs.add(HeaderField(name = "te", value = "trailers"))
      hs.add(HeaderField(name = "grpc-timeout", value = "300m"))
      match h2StartCall(conn, hs, false, 20000) {
        case Std.Core.Err(_) -> assertTrue(false, "start")
        case Std.Core.Ok(call) -> {
          var running = true
          while running {
            match h2NextEvent(call) {
              case H2CallHeaders(_, headers) -> {
                for f in headers {
                  if f.name == "grpc-status" {
                    grpcStatus = f.value
                  }
                }
              }
              case H2CallTrailers(headers) -> {
                for f in headers {
                  if f.name == "grpc-status" {
                    grpcStatus = f.value
                  }
                }
              }
              case H2CallEnded -> {
                running = false
              }
              case H2CallFailed(_) -> {
                running = false
              }
              case _ -> ()
            }
          }
        }
      }
      h2Close(conn)
    }
  }
  val took = Std.Time.nowEpochMillis() - started
  assertEqual(grpcStatus, "4", "DEADLINE_EXCEEDED")
  assertTrue(took >= 250i64 and took < 5000i64, "at the deadline: " + took.toString() + " ms")
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertEqualInt(probe.nextCode, 4, "DEADLINE_EXCEEDED on the server too")
  Grpc.stop(server, 1000)
}

test "failure: a panicking bidi handler is INTERNAL with no detail, and the channel and server go on" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Boom", bounded())
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  val text = readText(call)
  assertTrue(Str.startsWith(text, "ERR 13 "), "INTERNAL: " + text)
  assertFalse(Str.contains(text, "secret"), "no server internals in the message: " + text)
  assertTrue(probe.panicked, "the handler ran")
  Grpc.closeCall(call)
  val again = openCallOk(ch, "Echo", bounded())
  assertTrue(sendOk(again, repeated(5, 0)), "a healthy call afterwards")
  assertEqual(readText(again), "MSG 5", "is served")
  Grpc.halfClose(again)
  Grpc.closeCall(again)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "failure: an unknown method is UNIMPLEMENTED, and a unary route driven through openCall is answered, never hung" {
  val server = startPlain()
  val ch = openOk(server)
  val call = match Grpc.openCall(ch, "s", "Nope", bounded()) {
    case Std.Core.Ok(c) -> c
    case Std.Core.Err(st) -> panic("open: " + st.message)
  }
  Grpc.halfClose(call)
  assertTrue(Str.startsWith(readText(call), "ERR 12 "), "UNIMPLEMENTED")
  Grpc.closeCall(call)
  val two = openCallOk(ch, "Unary", bounded())
  assertTrue(sendOk(two, repeated(4, 0)), "one message")
  match Grpc.finishClientStream(two) {
    case Std.Core.Ok(r) -> assertEqualInt(
      r.length,
      4,
      "a unary route given one message answers it once the request ends"
    )
    case Std.Core.Err(st) -> assertTrue(false, "unary route: " + st.message)
  }
  Grpc.closeCall(two)
  Grpc.closeChannel(ch)
  Grpc.stop(server, 1000)
}

test "shutdown: stopping the server ends a bidi call in flight, and its handler's next() returns" {
  val server = startPlain()
  val ch = openOk(server)
  val call = openCallOk(ch, "Idle", bounded())
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  sleepMillis(100)
  val started = Std.Time.nowEpochMillis()
  Grpc.stop(server, 0)
  val text = readText(call)
  val took = Std.Time.nowEpochMillis() - started
  assertTrue(Str.startsWith(text, "ERR "), "the call failed: " + text)
  assertFalse(Str.startsWith(text, "ERR 0 "), "with a real error: " + text)
  assertTrue(took < 5000i64, "promptly: " + took.toString() + " ms")
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
}

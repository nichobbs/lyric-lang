//! tests/streaming_interop_dotnet_tests.l — the pure-Lyric server's client-streaming
//! and bidirectional routes driven by `Grpc.Net.Client` (docs/72 slice 9, D805).
//!
//! `Grpc.Net.Client` shares no code with the server, so it checks the framing,
//! half-close, trailers, status mapping, flow control and cancellation of
//! streamed requests against a mature implementation. The `Grpc.Core` bindings
//! are declared here: a test file driving the opposite side of a real protocol
//! is the documented exception to the kernel-only extern rule, and a fixture
//! must not ship in the library.
@cfg(target = "dotnet")
@test_module
package Grpc.StreamingInteropDotnetTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Time
import Std.Testing
import Std.HttpServerHost
import Grpc
import Grpc.Types
import Grpc.Server

extern type PeerChannel = "Grpc.Net.Client.GrpcChannel"

extern type PeerInvoker = "Grpc.Core.CallInvoker"

extern type PeerObj = "System.Object"

extern type PeerMarshaller = "Grpc.Core.Marshaller`1[System.Byte[]]"

extern type PeerReqMarshaller = "Grpc.Core.Marshaller`1[System.Object]"

extern type PeerMethod = "Grpc.Core.Method`2[System.Object,System.Byte[]]"

extern type PeerMethodType = "Grpc.Core.MethodType"

extern type PeerCallOptions = "Grpc.Core.CallOptions"

extern type PeerDateTime = "System.DateTime"

extern type PeerDuplexCall = "Grpc.Core.AsyncDuplexStreamingCall`2[System.Object,System.Byte[]]"

extern type PeerClientCall = "Grpc.Core.AsyncClientStreamingCall`2[System.Object,System.Byte[]]"

extern type PeerWriter = "Grpc.Core.IClientStreamWriter`1[System.Object]"

extern type PeerReader = "Grpc.Core.IAsyncStreamReader`1[System.Byte[]]"

extern type PeerTask = "System.Threading.Tasks.Task"

extern type PeerTaskBool = "System.Threading.Tasks.Task`1[System.Boolean]"

extern type PeerTaskBytes = "System.Threading.Tasks.Task`1[System.Byte[]]"

extern type PeerToken = "System.Threading.CancellationToken"

@externStatic
@externTarget("Grpc.Net.Client.GrpcChannel.ForAddress")
func forAddress(address: in String): PeerChannel = ()

@externInstance
@externTarget("Grpc.Net.Client.GrpcChannel.Dispose")
func channelDispose(ch: in PeerChannel): Unit = ()

@externInstance
@externTarget("Grpc.Net.Client.GrpcChannel.CreateCallInvoker")
func createInvoker(ch: in PeerChannel): PeerInvoker = ()

@externTarget("Grpc.Core.Marshaller`1..ctor")
func newMarshaller(
  serializer: in (slice[Byte]) -> slice[Byte], deserializer: in (slice[Byte]) -> slice[Byte]
): PeerMarshaller = ()

@externTarget("Grpc.Core.Marshaller`1..ctor")
func newReqMarshaller(
  serializer: in (PeerObj) -> slice[Byte], deserializer: in (slice[Byte]) -> PeerObj
): PeerReqMarshaller = ()

@externTarget("Grpc.Core.Method`2..ctor")
func newMethod(
  kind: in PeerMethodType,
  service: in String,
  name: in String,
  req: in PeerReqMarshaller,
  resp: in PeerMarshaller,
): PeerMethod = ()

@externStatic
@externTarget("System.Runtime.CompilerServices.Unsafe.As")
func asBytes(o: in PeerObj): slice[Byte] = ()

@externStatic
@externTarget("System.Runtime.CompilerServices.Unsafe.As")
func asObj(o: in slice[Byte]): PeerObj = ()

@externTarget("Grpc.Core.MethodType.ClientStreaming")
func methodClientStreaming(): PeerMethodType = ()

@externTarget("Grpc.Core.MethodType.DuplexStreaming")
func methodDuplexStreaming(): PeerMethodType = ()

@externStatic
@externTarget("System.DateTime.get_UtcNow")
func utcNow(): PeerDateTime = ()

@externInstance
@externTarget("System.DateTime.AddMilliseconds")
func addMillis(d: in PeerDateTime, ms: in Double): PeerDateTime = ()

@externInstance
@externTarget("Grpc.Core.CallOptions.WithDeadline")
func withDeadline(o: in PeerCallOptions, deadline: in PeerDateTime): PeerCallOptions = ()

@externInstance
@externTarget("Grpc.Core.CallInvoker.AsyncDuplexStreamingCall")
func invokerDuplex(inv: in PeerInvoker, m: in PeerMethod, host: in String, o: in PeerCallOptions): PeerDuplexCall = ()

@externInstance
@externTarget("Grpc.Core.CallInvoker.AsyncClientStreamingCall")
func invokerClientStreaming(
  inv: in PeerInvoker, m: in PeerMethod, host: in String, o: in PeerCallOptions
): PeerClientCall = ()

@externInstance
@externTarget("Grpc.Core.AsyncDuplexStreamingCall`2.get_RequestStream")
func duplexWriter(c: in PeerDuplexCall): PeerWriter = ()

@externInstance
@externTarget("Grpc.Core.AsyncDuplexStreamingCall`2.get_ResponseStream")
func duplexReader(c: in PeerDuplexCall): PeerReader = ()

@externInstance
@externTarget("Grpc.Core.AsyncDuplexStreamingCall`2.Dispose")
func duplexDispose(c: in PeerDuplexCall): Unit = ()

@externInstance
@externTarget("Grpc.Core.AsyncClientStreamingCall`2.get_RequestStream")
func clientWriter(c: in PeerClientCall): PeerWriter = ()

@externInstance
@externTarget("Grpc.Core.AsyncClientStreamingCall`2.get_ResponseAsync")
func clientResponse(c: in PeerClientCall): PeerTaskBytes = ()

@externInstance
@externTarget("Grpc.Core.AsyncClientStreamingCall`2.Dispose")
func clientDispose(c: in PeerClientCall): Unit = ()

@externInstance
@externTarget("Grpc.Core.IAsyncStreamWriter`1.WriteAsync")
func writeAsync(w: in PeerWriter, message: in slice[Byte]): PeerTask = ()

@externInstance
@externTarget("Grpc.Core.IClientStreamWriter`1.CompleteAsync")
func completeAsync(w: in PeerWriter): PeerTask = ()

@externInstance
@externTarget("Grpc.Core.IAsyncStreamReader`1.MoveNext")
func moveNext(r: in PeerReader, token: in PeerToken): PeerTaskBool = ()

@externInstance
@externTarget("Grpc.Core.IAsyncStreamReader`1.get_Current")
func current(r: in PeerReader): slice[Byte] = ()

@externTarget("System.Threading.CancellationToken.get_None")
func noToken(): PeerToken = ()

@externInstance
@externTarget("System.Threading.Tasks.Task.Wait")
func taskWait(t: in PeerTask): Unit = ()

@externInstance
@externTarget("System.Threading.Tasks.Task.Wait")
func taskWaitFor(t: in PeerTask, milliseconds: in Int): Bool = ()

@externInstance
@externTarget("System.Threading.Tasks.Task`1.get_Result")
func boolResult(t: in PeerTaskBool): Bool = ()

@externInstance
@externTarget("System.Threading.Tasks.Task`1.get_Result")
func bytesResult(t: in PeerTaskBytes): slice[Byte] = ()

func bytesMarshaller(): PeerMarshaller {
  newMarshaller({ b: slice[Byte] -> b }, { b: slice[Byte] -> b })
}

// `IAsyncStreamWriter<T>` is contravariant, and the binding calls it as the
// erased `<object>` instantiation, which a writer over `byte[]` is not: the
// request type is `object` (one `byte[]` per message) so the cast holds
// (docs/66 gap 2).
func requestMarshaller(): PeerReqMarshaller {
  newReqMarshaller({ o: PeerObj -> asBytes(o) }, { b: slice[Byte] -> asObj(b) })
}

func options(timeoutMs: in Int): PeerCallOptions {
  var o: PeerCallOptions = default()
  if timeoutMs > 0 {
    o = withDeadline(o, addMillis(utcNow(), timeoutMs.toDouble()))
  }
  o
}

ref record PeerHandle {
  channel: PeerChannel
}

ref record PeerDuplex {
  call: PeerDuplexCall
  writer: PeerWriter
  reader: PeerReader
}

ref record PeerClientStream {
  call: PeerClientCall
  writer: PeerWriter
}

func open(address: in String): Result[PeerHandle, String] {
  try {
    Ok(value = PeerHandle(channel = forAddress(address)))
  } catch Bug as b {
    Err(error = b.message)
  }
}

func close(h: in PeerHandle): Unit {
  channelDispose(h.channel)
}

/// A bidirectional call to `/service/method`; `timeoutMs` 0 is no deadline.
func openDuplex(
  h: in PeerHandle, service: in String, method: in String, timeoutMs: in Int
): Result[PeerDuplex, GrpcStatus] {
  try {
    val m = newMethod(methodDuplexStreaming(), service, method, requestMarshaller(), bytesMarshaller())
    val call = invokerDuplex(createInvoker(h.channel), m, "", options(timeoutMs))
    Ok(value = PeerDuplex(call = call, writer = duplexWriter(call), reader = duplexReader(call)))
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

func duplexWrite(d: in PeerDuplex, message: in slice[Byte]): Result[Unit, GrpcStatus] {
  try {
    taskWait(writeAsync(d.writer, message))
    Ok(value = ())
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

func duplexComplete(d: in PeerDuplex): Result[Unit, GrpcStatus] {
  try {
    taskWait(completeAsync(d.writer))
    Ok(value = ())
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

/// `Ok(Some)` per message, `Ok(None)` at the clean end, `Err` with the call's status.
func duplexRead(d: in PeerDuplex): Result[Option[slice[Byte]], GrpcStatus] {
  try {
    if boolResult(moveNext(d.reader, noToken())) {
      Ok(value = Some(value = current(d.reader)))
    } else {
      Ok(value = None)
    }
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

func duplexClose(d: in PeerDuplex): Unit {
  duplexDispose(d.call)
}

func openClientStream(
  h: in PeerHandle, service: in String, method: in String, timeoutMs: in Int
): Result[PeerClientStream, GrpcStatus] {
  try {
    val m = newMethod(methodClientStreaming(), service, method, requestMarshaller(), bytesMarshaller())
    val call = invokerClientStreaming(createInvoker(h.channel), m, "", options(timeoutMs))
    Ok(value = PeerClientStream(call = call, writer = clientWriter(call)))
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

func clientWrite(c: in PeerClientStream, message: in slice[Byte]): Result[Unit, GrpcStatus] {
  try {
    taskWait(writeAsync(c.writer, message))
    Ok(value = ())
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

/// A write that gives the call `milliseconds` to take the message: `Ok(true)` when it completed, `Ok(false)` when it is
/// still pending after that. Grpc.Net.Client 2.65 leaves a write that was blocked on flow control pending for good when
/// the server ends the call first (a trailers-only response, then RST_STREAM(NO_ERROR), RFC 9113 section 8.1), so a
/// test of that ending must not wait on the write without a bound (#10019).
func clientWriteWithin(c: in PeerClientStream, message: in slice[Byte], milliseconds: in Int): Result[Bool, GrpcStatus] {
  try {
    Ok(value = taskWaitFor(writeAsync(c.writer, message), milliseconds))
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

/// The call's single response, or the status the call ended with, without completing the request stream.
func clientResponseOrStatus(c: in PeerClientStream): Result[slice[Byte], GrpcStatus] {
  try {
    Ok(value = bytesResult(clientResponse(c.call)))
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

/// Complete the request stream and wait for the single response.
func clientFinish(c: in PeerClientStream): Result[slice[Byte], GrpcStatus] {
  try {
    taskWait(completeAsync(c.writer))
    Ok(value = bytesResult(clientResponse(c.call)))
  } catch Bug as b {
    Err(error = statusFromException(b.typeName, b.message))
  }
}

func clientClose(c: in PeerClientStream): Unit {
  clientDispose(c.call)
}

func repeated(n: in Int, v: in Int): slice[Byte] {
  val acc: List[Byte] = newListWithCapacity(n)
  var i = 0
  while i < n {
    acc.add(((v + i) % 251).toByte())
    i = i + 1
  }
  acc.toArray()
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

ref record Probe {
  var nextDone: Bool
  var nextCode: Int
}

val probe: Probe = Probe(nextDone = false, nextCode = -2)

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

func failAfterTwo(
  next: in () -> Result[Option[slice[Byte]], GrpcStatus], meta: in slice[GrpcMetadataEntry]
): Result[slice[Byte], GrpcStatus] {
  val _ = next()
  val _ = next()
  Std.Core.Err(Grpc.failedPrecondition("two is enough"))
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

/// Answers after the half-close, then keeps the call open until told it is over.
func answerAfterEnd(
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
  val _ = emit(encodeUtf8("total:" + count.toString()))
  Std.Core.Ok(())
}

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
        probe.nextCode = statusCodeToInt(st.code)
        reading = false
      }
    }
  }
  probe.nextDone = true
  Std.Core.Ok(())
}

func startStreamServer(): GrpcServerHandle {
  probe.nextDone = false
  probe.nextCode = -2
  var r = Grpc.create()
  r = Grpc.addClientStreaming(r, "test.Stream", "Sum", sum)
  r = Grpc.addClientStreaming(r, "test.Stream", "FailAfterTwo", failAfterTwo)
  r = Grpc.addBidiStreaming(r, "test.Stream", "Echo", echoBidi)
  r = Grpc.addBidiStreaming(r, "test.Stream", "AnswerAfterEnd", answerAfterEnd)
  r = Grpc.addBidiStreaming(r, "test.Stream", "Idle", idle)
  Grpc.startHandleAt(r, "127.0.0.1", 0)
}

func peerOpen(server: in GrpcServerHandle): PeerHandle {
  match open("http://127.0.0.1:" + Grpc.serverPort(server).toString()) {
    case Std.Core.Ok(h) -> h
    case Std.Core.Err(m) -> panic("peer open failed: " + m)
  }
}

func duplexOk(h: in PeerHandle, method: in String, timeoutMs: in Int): PeerDuplex {
  match openDuplex(h, "test.Stream", method, timeoutMs) {
    case Std.Core.Ok(d) -> d
    case Std.Core.Err(st) -> panic("openDuplex failed: " + st.message)
  }
}

func streamOk(h: in PeerHandle, method: in String, timeoutMs: in Int): PeerClientStream {
  match openClientStream(h, "test.Stream", method, timeoutMs) {
    case Std.Core.Ok(c) -> c
    case Std.Core.Err(st) -> panic("openClientStream failed: " + st.message)
  }
}

func readLen(d: in PeerDuplex): Int {
  match duplexRead(d) {
    case Std.Core.Ok(m) -> match m { case Some(b) -> b.length; case None -> -1 }
    case Std.Core.Err(_) -> -2
  }
}

func code(st: in GrpcStatus): Int {
  statusCodeToInt(st.code)
}

test "Grpc.Net.Client: a client-streaming call is summed by the server, small and larger than the window" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val c = streamOk(peer, "Sum", 30000)
  match clientWrite(c, repeated(10, 1)) {
    case Std.Core.Ok(_) -> ()
    case Std.Core.Err(st) -> assertTrue(false, "write 1: " + st.message)
  }
  match clientWrite(c, repeated(300000, 2)) {
    case Std.Core.Ok(_) -> ()
    case Std.Core.Err(st) -> assertTrue(false, "write 2: " + st.message)
  }
  match clientFinish(c) {
    case Std.Core.Ok(r) -> assertEqual(
      match tryDecodeUtf8(r) { case Some(t) -> t; case None -> "" },
      "2:300010",
      "response"
    )
    case Std.Core.Err(st) -> assertTrue(false, "finish: " + st.message)
  }
  clientClose(c)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a client-streaming call with no messages reaches the handler as an empty stream" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val c = streamOk(peer, "Sum", 30000)
  match clientFinish(c) {
    case Std.Core.Ok(r) -> assertEqual(match tryDecodeUtf8(r) { case Some(t) -> t; case None -> "" }, "0:0", "response")
    case Std.Core.Err(st) -> assertTrue(false, "finish: " + st.message)
  }
  clientClose(c)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a handler status chosen mid-stream reaches the client with its code and message" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val c = streamOk(peer, "FailAfterTwo", 30000)
  var ended = false
  var i = 0
  while not ended and i < 100 {
    match clientWriteWithin(c, repeated(60000, i), 5000) {
      case Std.Core.Ok(done) -> {
        ended = not done
      }
      case Std.Core.Err(_) -> {
        ended = true
      }
    }
    i = i + 1
  }
  assertTrue(ended, "the client was never stopped by the server's answer")
  match clientResponseOrStatus(c) {
    case Std.Core.Ok(_) -> assertTrue(false, "finish succeeded")
    case Std.Core.Err(st) -> {
      assertEqualInt(code(st), 9, "FAILED_PRECONDITION: " + st.message)
      assertEqual(st.message, "two is enough", "message")
    }
  }
  clientClose(c)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a bidirectional echo, in turn, then the half-close ends it" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val d = duplexOk(peer, "Echo", 30000)
  var i = 0
  while i < 20 {
    val m = repeated(5 + i * 1000, i)
    match duplexWrite(d, m) {
      case Std.Core.Ok(_) -> ()
      case Std.Core.Err(st) -> assertTrue(false, "write " + i.toString() + ": " + st.message)
    }
    match duplexRead(d) {
      case Std.Core.Ok(r) -> match r {
        case Some(b) -> assertTrue(sameBytes(b, m), "echo " + i.toString())
        case None -> assertTrue(false, "echo " + i.toString() + " missing")
      }
      case Std.Core.Err(st) -> assertTrue(false, "read " + i.toString() + ": " + st.message)
    }
    i = i + 1
  }
  match duplexComplete(d) {
    case Std.Core.Ok(_) -> ()
    case Std.Core.Err(st) -> assertTrue(false, "complete: " + st.message)
  }
  assertEqualInt(readLen(d), -1, "the response ends cleanly")
  duplexClose(d)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a message larger than every window goes out and comes back intact" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val d = duplexOk(peer, "Echo", 30000)
  val big = repeated(3000000, 4)
  val done = newSem(0)
  startTask({ -> runGuarded({ -> val _ = duplexWrite(d, big); semPost(done) }, { _ -> semPost(done) }) })
  match duplexRead(d) {
    case Std.Core.Ok(r) -> match r {
      case Some(b) -> {
        assertEqualInt(b.length, 3000000, "length")
        assertTrue(sameBytes(b, big), "bytes")
      }
      case None -> assertTrue(false, "no echo")
    }
    case Std.Core.Err(st) -> assertTrue(false, "read: " + st.message)
  }
  semWait(done)
  val _ = duplexComplete(d)
  assertEqualInt(readLen(d), -1, "end")
  duplexClose(d)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: the server answers after the client half-closed" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val d = duplexOk(peer, "AnswerAfterEnd", 30000)
  var i = 0
  while i < 3 {
    val _ = duplexWrite(d, repeated(10, i))
    i = i + 1
  }
  val _ = duplexComplete(d)
  match duplexRead(d) {
    case Std.Core.Ok(r) -> match r {
      case Some(b) -> assertEqual(
        match tryDecodeUtf8(b) { case Some(t) -> t; case None -> "" },
        "total:3",
        "answer"
      )
      case None -> assertTrue(false, "no answer")
    }
    case Std.Core.Err(st) -> assertTrue(false, "read: " + st.message)
  }
  assertEqualInt(readLen(d), -1, "then the end")
  duplexClose(d)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a client deadline ends an idle bidirectional call, and the channel stays usable" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val d = duplexOk(peer, "Idle", 400)
  val _ = duplexWrite(d, repeated(10, 0))
  match duplexRead(d) {
    case Std.Core.Ok(_) -> assertTrue(false, "read succeeded")
    case Std.Core.Err(st) -> assertEqualInt(code(st), 4, "DEADLINE_EXCEEDED: " + st.message)
  }
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertTrue(
    probe.nextCode == 4 or probe.nextCode == 1,
    "DEADLINE_EXCEEDED or CANCELLED on the server: " + probe.nextCode.toString()
  )
  duplexClose(d)
  val again = duplexOk(peer, "Echo", 30000)
  val _ = duplexWrite(again, repeated(7, 0))
  assertEqualInt(readLen(again), 7, "a later call on the same channel")
  duplexClose(again)
  close(peer)
  Grpc.stop(server, 1000)
}

test "Grpc.Net.Client: a client that disposes a running call lets the server's next() return CANCELLED" {
  val server = startStreamServer()
  val peer = peerOpen(server)
  val d = duplexOk(peer, "Idle", 30000)
  val _ = duplexWrite(d, repeated(10, 0))
  sleepMillis(150)
  duplexClose(d)
  assertTrue(waitFor(4000, { -> probe.nextDone }), "the handler's next() returned")
  assertEqualInt(probe.nextCode, 1, "CANCELLED")
  close(peer)
  assertTrue(waitFor(3000, { -> Grpc.Server.openCalls(server) == 0 }), "the server holds no call state")
  Grpc.stop(server, 1000)
}

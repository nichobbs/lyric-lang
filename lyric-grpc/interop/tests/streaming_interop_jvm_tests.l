//! tests/streaming_interop_jvm_tests.l — client-streaming and bidirectional calls
//! against grpc-java, in both directions (docs/72 slice 9, D805).
//!
//!   - grpc-java's client (`ClientCalls.asyncBidiStreamingCall` and
//!     `asyncClientStreamingCall`) drives the pure-Lyric server
//!     (`Grpc.addClientStreaming`, `Grpc.addBidiStreaming`).
//!   - The pure-Lyric client (`Grpc.openCall` and friends) drives an in-process
//!     grpc-java server whose routes are `impl`s of `ServerCalls`'
//!     `BidiStreamingMethod` and `ClientStreamingMethod`.
//!
//! grpc-java shares no code with either side, so it checks the framing,
//! half-close, trailers, status mapping, flow control and cancellation. The
//! bindings are declared here: a test file driving the opposite side of a real
//! protocol is the documented exception to the kernel-only extern rule, and a
//! fixture must not ship in the library. Every wait is bounded.
@cfg(target = "jvm")
@test_module
package Grpc.StreamingInteropJvmTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Time
import Std.String as Str
import Std.Testing
import Std.HttpServerHost
import Grpc
import Grpc.Types
import Grpc.Server

extern type JInputStream = "java.io.InputStream"

extern type JByteArrayInputStream = "java.io.ByteArrayInputStream"

extern type JList = "java.util.List"

extern type JCollections = "java.util.Collections"

extern type JThrowable = "java.lang.Throwable"

extern type JServer = "io.grpc.Server"

extern type JServerBuilder = "io.grpc.ServerBuilder"

extern type JServerServiceDefinition = "io.grpc.ServerServiceDefinition"

extern type JServiceBuilder = "io.grpc.ServerServiceDefinition$Builder"

extern type JServerCallHandler = "io.grpc.ServerCallHandler"

extern type JBidiMethod = "io.grpc.stub.ServerCalls$BidiStreamingMethod"

extern type JClientStreamingMethod = "io.grpc.stub.ServerCalls$ClientStreamingMethod"

extern type JStreamObserver = "io.grpc.stub.StreamObserver"

extern type JClientCalls = "io.grpc.stub.ClientCalls"

extern type JClientCall = "io.grpc.ClientCall"

extern type JCallOptions = "io.grpc.CallOptions"

extern type JTimeUnit = "java.util.concurrent.TimeUnit"

extern type JManagedChannel = "io.grpc.ManagedChannel"

extern type JManagedChannelBuilder = "io.grpc.ManagedChannelBuilder"

extern type JMethodDescriptor = "io.grpc.MethodDescriptor"

extern type JMethodDescriptorBuilder = "io.grpc.MethodDescriptor$Builder"

extern type JMarshaller = "io.grpc.MethodDescriptor$Marshaller"

extern type JMethodType = "io.grpc.MethodDescriptor$MethodType"

extern type JStatus = "io.grpc.Status"

extern type JStatusCode = "io.grpc.Status$Code"

@externStatic
@externTarget("io.grpc.stub.ServerCalls.asyncBidiStreamingCall")
func bidiHandler(m: in JBidiMethod): JServerCallHandler = ()

@externStatic
@externTarget("io.grpc.stub.ServerCalls.asyncClientStreamingCall")
func clientStreamingHandler(m: in JClientStreamingMethod): JServerCallHandler = ()

@externStatic
@externTarget("io.grpc.stub.ClientCalls.asyncBidiStreamingCall")
func asyncBidi(call: in JClientCall, responses: in JStreamObserver): JStreamObserver = ()

@externStatic
@externTarget("io.grpc.stub.ClientCalls.asyncClientStreamingCall")
func asyncClientStreaming(call: in JClientCall, responses: in JStreamObserver): JStreamObserver = ()

@externStatic
@externTarget("io.grpc.Status.fromThrowable")
func statusOf(t: in JThrowable): JStatus = ()

@externStatic
@externTarget("io.grpc.MethodDescriptor.newBuilder")
func methodDescriptorBuilder(req: in JMarshaller, resp: in JMarshaller): JMethodDescriptorBuilder = ()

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

func buildMethod(service: in String, method: in String, kind: in JMethodType): JMethodDescriptor {
  val marshaller: JMarshaller = StreamMarshaller(tag = 0)
  val b = methodDescriptorBuilder(marshaller, marshaller)
  val _ = b.setType(kind)
  val _ = b.setFullMethodName(JMethodDescriptor.generateFullMethodName(service, method))
  b.build()
}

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

func code(st: in GrpcStatus): Int {
  statusCodeToInt(st.code)
}

func text(b: in slice[Byte]): String {
  match tryDecodeUtf8(b) {
    case Some(t) -> t
    case None -> "<not utf8>"
  }
}

ref record Probe {
  var nextDone: Bool
  var nextCode: Int
  var javaCancelled: Bool
}

val probe: Probe = Probe(nextDone = false, nextCode = -2, javaCancelled = false)

func resetProbe(): Unit {
  probe.nextDone = false
  probe.nextCode = -2
  probe.javaCancelled = false
}

// ═══ Direction 1: the pure-Lyric server, driven by grpc-java ═════════════════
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

func startLyricServer(): GrpcServerHandle {
  resetProbe()
  var r = Grpc.create()
  r = Grpc.addClientStreaming(r, "test.Stream", "Sum", sum)
  r = Grpc.addClientStreaming(r, "test.Stream", "FailAfterTwo", failAfterTwo)
  r = Grpc.addBidiStreaming(r, "test.Stream", "Echo", echoBidi)
  r = Grpc.addBidiStreaming(r, "test.Stream", "AnswerAfterEnd", answerAfterEnd)
  r = Grpc.addBidiStreaming(r, "test.Stream", "Idle", idle)
  Grpc.startHandleAt(r, "127.0.0.1", 0)
}

// What a grpc-java response observer received, for a reader to take from.
ref record Msg {
  data: slice[Byte]
}

ref record Inbox {
  guard: Mutex
  signal: Semaphore
  items: List[Msg]
  var head: Int
  var done: Bool
  var failed: Bool
  var statusText: String
  var statusCode: Int
}

func newInbox(): Inbox {
  Inbox(
    guard = newMutex(),
    signal = newSem(0),
    items = newList(),
    head = 0,
    done = false,
    failed = false,
    statusText = "",
    statusCode = 0
  )
}

func inboxPush(inbox: in Inbox, data: in slice[Byte]): Unit {
  lock(inbox.guard)
  inbox.items.add(Msg(data = data))
  unlock(inbox.guard)
  semPost(inbox.signal)
}

func inboxFinish(inbox: in Inbox, failed: in Bool, code: in Int, statusText: in String): Unit {
  lock(inbox.guard)
  inbox.done = true
  inbox.failed = failed
  inbox.statusCode = code
  inbox.statusText = statusText
  unlock(inbox.guard)
  semPost(inbox.signal)
}

record ResponseObserver {
  inbox: Inbox
}

impl JStreamObserver for ResponseObserver {
  func onNext(value: in JInputStream): Unit {
    inboxPush(self.inbox, streamToBytes(value))
  }

  func onError(t: in JThrowable): Unit {
    val st = statusOf(t)
    inboxFinish(self.inbox, true, st.getCode().value(), st.toString())
  }

  func onCompleted(): Unit {
    inboxFinish(self.inbox, false, 0, "")
  }
}

/// One grpc-java call: its request observer, the call (to cancel) and the
/// inbox its response observer fills.
ref record JCall {
  call: JClientCall
  requests: JStreamObserver
  inbox: Inbox
}

ref record JChannel {
  channel: JManagedChannel
}

func javaOpen(server: in GrpcServerHandle): JChannel {
  val b = JManagedChannelBuilder.forTarget("127.0.0.1:" + Grpc.serverPort(server).toString())
  val _ = b.usePlaintext()
  JChannel(channel = b.build())
}

func callOptionsFor(timeoutMs: in Int): JCallOptions {
  if timeoutMs > 0 {
    JCallOptions.DEFAULT.withDeadlineAfter(timeoutMs.toLong(), JTimeUnit.MILLISECONDS)
  } else {
    JCallOptions.DEFAULT
  }
}

func javaCall(ch: in JChannel, service: in String, method: in String, kind: in JMethodType, timeoutMs: in Int): JCall {
  val inbox = newInbox()
  val responses: JStreamObserver = ResponseObserver(inbox = inbox)
  val call = ch.channel.newCall(buildMethod(service, method, kind), callOptionsFor(timeoutMs))
  val requests = if kind == JMethodType.CLIENT_STREAMING {
    asyncClientStreaming(call, responses)
  } else {
    asyncBidi(call, responses)
  }
  JCall(call = call, requests = requests, inbox = inbox)
}

/// The next response: its length, -1 at the clean end, -2 on a failed call.
func javaRead(c: in JCall): Int {
  var result = -3
  var decided = false
  var waited = 0
  while not decided {
    lock(c.inbox.guard)
    if c.inbox.head < c.inbox.items.count {
      val m: Msg = c.inbox.items[c.inbox.head]
      c.inbox.head = c.inbox.head + 1
      result = m.data.length
      decided = true
    } else if c.inbox.done {
      result = if c.inbox.failed { -2 } else { -1 }
      decided = true
    }
    unlock(c.inbox.guard)
    if not decided {
      if waited > 40 {
        return -3
      }
      semWait(c.inbox.signal)
      waited = waited + 1
    }
  }
  result
}

func javaReadBytes(c: in JCall): Option[slice[Byte]] {
  var found: Option[slice[Byte]] = None
  lock(c.inbox.guard)
  if c.inbox.head < c.inbox.items.count {
    val m: Msg = c.inbox.items[c.inbox.head]
    c.inbox.head = c.inbox.head + 1
    found = Some(value = m.data)
  }
  unlock(c.inbox.guard)
  found
}

func javaWaitDone(c: in JCall, ms: in Int): Bool {
  waitFor(ms, { -> lock(c.inbox.guard); val d = c.inbox.done; unlock(c.inbox.guard); d })
}

func javaWaitMessage(c: in JCall, ms: in Int): Bool {
  waitFor(ms, { -> lock(c.inbox.guard); val has = c.inbox.head < c.inbox.items.count; unlock(c.inbox.guard); has })
}

test "grpc-java client: a client-streaming call is summed by the server, small and larger than the window" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Sum", JMethodType.CLIENT_STREAMING, 30000)
  c.requests.onNext(bytesToStream(repeated(10, 1)))
  c.requests.onNext(bytesToStream(repeated(300000, 2)))
  c.requests.onCompleted()
  assertTrue(javaWaitMessage(c, 10000), "a response arrived")
  match javaReadBytes(c) {
    case Some(b) -> assertEqual(text(b), "2:300010", "response")
    case None -> assertTrue(false, "no response")
  }
  assertTrue(javaWaitDone(c, 5000), "and the call completed")
  assertFalse(c.inbox.failed, "cleanly")
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: a client-streaming call with no messages reaches the handler as an empty stream" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Sum", JMethodType.CLIENT_STREAMING, 30000)
  c.requests.onCompleted()
  assertTrue(javaWaitMessage(c, 10000), "a response arrived")
  match javaReadBytes(c) {
    case Some(b) -> assertEqual(text(b), "0:0", "response")
    case None -> assertTrue(false, "no response")
  }
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: a handler status chosen mid-stream reaches the client with its code and message" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "FailAfterTwo", JMethodType.CLIENT_STREAMING, 30000)
  var i = 0
  while i < 5 {
    c.requests.onNext(bytesToStream(repeated(1000, i)))
    i = i + 1
  }
  assertTrue(javaWaitDone(c, 10000), "the call ended")
  assertTrue(c.inbox.failed, "with an error")
  assertEqualInt(c.inbox.statusCode, 9, "FAILED_PRECONDITION: " + c.inbox.statusText)
  assertTrue(Str.contains(c.inbox.statusText, "two is enough"), "its message: " + c.inbox.statusText)
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: a bidirectional echo, in turn, then the half-close ends it" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Echo", JMethodType.BIDI_STREAMING, 30000)
  var i = 0
  while i < 20 {
    val m = repeated(5 + i * 1000, i)
    c.requests.onNext(bytesToStream(m))
    assertTrue(javaWaitMessage(c, 10000), "echo " + i.toString() + " arrived")
    match javaReadBytes(c) {
      case Some(b) -> assertTrue(sameBytes(b, m), "echo " + i.toString())
      case None -> assertTrue(false, "echo " + i.toString() + " missing")
    }
    i = i + 1
  }
  c.requests.onCompleted()
  assertTrue(javaWaitDone(c, 10000), "the response ended")
  assertFalse(c.inbox.failed, "cleanly")
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: messages larger than every window go out and come back intact, 100 of them" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Echo", JMethodType.BIDI_STREAMING, 60000)
  var i = 0
  while i < 100 {
    c.requests.onNext(bytesToStream(repeated(40000, i)))
    i = i + 1
  }
  c.requests.onNext(bytesToStream(repeated(3000000, 9)))
  c.requests.onCompleted()
  var intact = true
  var n = 0
  while n < 100 {
    assertTrue(javaWaitMessage(c, 20000), "message " + n.toString() + " arrived")
    match javaReadBytes(c) {
      case Some(b) -> {
        if not sameBytes(b, repeated(40000, n)) {
          intact = false
        }
      }
      case None -> {
        intact = false
      }
    }
    n = n + 1
  }
  assertTrue(intact, "100 messages intact and in order")
  assertTrue(javaWaitMessage(c, 20000), "the 3 MB message arrived")
  match javaReadBytes(c) {
    case Some(b) -> assertTrue(sameBytes(b, repeated(3000000, 9)), "3 MB intact")
    case None -> assertTrue(false, "3 MB missing")
  }
  assertTrue(javaWaitDone(c, 10000), "the response ended")
  assertFalse(c.inbox.failed, "cleanly")
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: the server answers after the client half-closed" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "AnswerAfterEnd", JMethodType.BIDI_STREAMING, 30000)
  var i = 0
  while i < 3 {
    c.requests.onNext(bytesToStream(repeated(10, i)))
    i = i + 1
  }
  c.requests.onCompleted()
  assertTrue(javaWaitMessage(c, 10000), "the answer arrived")
  match javaReadBytes(c) {
    case Some(b) -> assertEqual(text(b), "total:3", "answer")
    case None -> assertTrue(false, "no answer")
  }
  assertTrue(javaWaitDone(c, 5000), "then the end")
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: a client deadline ends an idle bidirectional call, and the channel stays usable" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Idle", JMethodType.BIDI_STREAMING, 400)
  c.requests.onNext(bytesToStream(repeated(10, 0)))
  assertTrue(javaWaitDone(c, 5000), "the call ended")
  assertEqualInt(c.inbox.statusCode, 4, "DEADLINE_EXCEEDED: " + c.inbox.statusText)
  assertTrue(waitFor(3000, { -> probe.nextDone }), "the handler's next() returned")
  assertTrue(
    probe.nextCode == 4 or probe.nextCode == 1,
    "DEADLINE_EXCEEDED or CANCELLED on the server: " + probe.nextCode.toString()
  )
  val again = javaCall(ch, "test.Stream", "Echo", JMethodType.BIDI_STREAMING, 30000)
  again.requests.onNext(bytesToStream(repeated(7, 0)))
  assertTrue(javaWaitMessage(again, 10000), "a later call on the same channel")
  again.requests.onCompleted()
  val _ = ch.channel.shutdownNow()
  Grpc.stop(server, 1000)
}

test "grpc-java client: a client that cancels a running call lets the server's next() return CANCELLED" {
  val server = startLyricServer()
  val ch = javaOpen(server)
  val c = javaCall(ch, "test.Stream", "Idle", JMethodType.BIDI_STREAMING, 30000)
  c.requests.onNext(bytesToStream(repeated(10, 0)))
  sleepMillis(200)
  val noCause: JThrowable = default()
  c.call.cancel("test cancel", noCause)
  assertTrue(waitFor(4000, { -> probe.nextDone }), "the handler's next() returned")
  assertEqualInt(probe.nextCode, 1, "CANCELLED")
  val _ = ch.channel.shutdownNow()
  assertTrue(waitFor(3000, { -> Grpc.Server.openCalls(server) == 0 }), "the server holds no call state")
  Grpc.stop(server, 1000)
}

// ═══ Direction 2: the pure-Lyric client, against a grpc-java server ══════════
func okStatus(): JStatus {
  JStatus.OK
}

record SumRequests {
  sink: JStreamObserver
  state: SumState
}

ref record SumState {
  var count: Int
  var total: Int
}

impl JStreamObserver for SumRequests {
  func onNext(value: in JInputStream): Unit {
    self.state.count = self.state.count + 1
    self.state.total = self.state.total + streamToBytes(value).length
  }

  func onError(t: in JThrowable): Unit {
    probe.javaCancelled = true
  }

  func onCompleted(): Unit {
    self.sink.onNext(bytesToStream(encodeUtf8(self.state.count.toString() + ":" + self.state.total.toString())))
    self.sink.onCompleted()
  }
}

record SumMethod {
  tag: Int
}

impl JClientStreamingMethod for SumMethod {
  func invoke(responses: in JStreamObserver): JStreamObserver {
    val o: JStreamObserver = SumRequests(sink = responses, state = SumState(count = 0, total = 0))
    o
  }
}

record FailRequests {
  sink: JStreamObserver
  state: SumState
}

impl JStreamObserver for FailRequests {
  func onNext(value: in JInputStream): Unit {
    self.state.count = self.state.count + 1
    if self.state.count == 2 {
      self.sink.onError(JStatus.FAILED_PRECONDITION.withDescription("two is enough").asRuntimeException())
    }
  }

  func onError(t: in JThrowable): Unit {
    probe.javaCancelled = true
  }

  func onCompleted(): Unit {
    ()
  }
}

record FailMethod {
  tag: Int
}

impl JClientStreamingMethod for FailMethod {
  func invoke(responses: in JStreamObserver): JStreamObserver {
    val o: JStreamObserver = FailRequests(sink = responses, state = SumState(count = 0, total = 0))
    o
  }
}

record EchoRequests {
  sink: JStreamObserver
}

impl JStreamObserver for EchoRequests {
  func onNext(value: in JInputStream): Unit {
    self.sink.onNext(drainToStream(value))
  }

  func onError(t: in JThrowable): Unit {
    probe.javaCancelled = true
  }

  func onCompleted(): Unit {
    self.sink.onCompleted()
  }
}

record EchoMethod {
  tag: Int
}

impl JBidiMethod for EchoMethod {
  func invoke(responses: in JStreamObserver): JStreamObserver {
    val o: JStreamObserver = EchoRequests(sink = responses)
    o
  }
}

record AfterEndRequests {
  sink: JStreamObserver
  state: SumState
}

impl JStreamObserver for AfterEndRequests {
  func onNext(value: in JInputStream): Unit {
    self.state.count = self.state.count + 1
  }

  func onError(t: in JThrowable): Unit {
    probe.javaCancelled = true
  }

  func onCompleted(): Unit {
    self.sink.onNext(bytesToStream(encodeUtf8("total:" + self.state.count.toString())))
    self.sink.onCompleted()
  }
}

record AfterEndMethod {
  tag: Int
}

impl JBidiMethod for AfterEndMethod {
  func invoke(responses: in JStreamObserver): JStreamObserver {
    val o: JStreamObserver = AfterEndRequests(sink = responses, state = SumState(count = 0, total = 0))
    o
  }
}

record IdleRequests {
  tag: Int
}

impl JStreamObserver for IdleRequests {
  func onNext(value: in JInputStream): Unit {
    ()
  }

  func onError(t: in JThrowable): Unit {
    probe.javaCancelled = true
  }

  func onCompleted(): Unit {
    ()
  }
}

record IdleMethod {
  tag: Int
}

impl JBidiMethod for IdleMethod {
  func invoke(responses: in JStreamObserver): JStreamObserver {
    val o: JStreamObserver = IdleRequests(tag = 0)
    o
  }
}

func registerBidi(b: in JServiceBuilder, name: in String, m: in JBidiMethod): Unit {
  val _ = b.addMethod(buildMethod("test.Stream", name, JMethodType.BIDI_STREAMING), bidiHandler(m))
}

func registerClientStreaming(b: in JServiceBuilder, name: in String, m: in JClientStreamingMethod): Unit {
  val _ = b.addMethod(buildMethod("test.Stream", name, JMethodType.CLIENT_STREAMING), clientStreamingHandler(m))
}

func startJavaServer(): JServer {
  resetProbe()
  val b = JServerServiceDefinition.builder("test.Stream")
  val sumM: JClientStreamingMethod = SumMethod(tag = 0)
  val failM: JClientStreamingMethod = FailMethod(tag = 0)
  val echoM: JBidiMethod = EchoMethod(tag = 0)
  val afterM: JBidiMethod = AfterEndMethod(tag = 0)
  val idleM: JBidiMethod = IdleMethod(tag = 0)
  registerClientStreaming(b, "Sum", sumM)
  registerClientStreaming(b, "FailAfterTwo", failM)
  registerBidi(b, "Echo", echoM)
  registerBidi(b, "AnswerAfterEnd", afterM)
  registerBidi(b, "Idle", idleM)
  val server = JServerBuilder.forPort(0).addService(b.build()).build()
  val _ = server.start()
  server
}

func lyricChannel(server: in JServer): GrpcChannel {
  match Grpc.openChannel("http://127.0.0.1:" + server.getPort().toString()) {
    case Std.Core.Ok(ch) -> ch
    case Std.Core.Err(m) -> panic("openChannel failed: " + m)
  }
}

func bounded(): GrpcCallOptions {
  Grpc.withTimeout(Grpc.defaultOptions(), 30000)
}

func lyricCall(ch: in GrpcChannel, method: in String, o: in GrpcCallOptions): GrpcCall {
  match Grpc.openCall(ch, "test.Stream", method, o) {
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

func readText(call: in GrpcCall): String {
  match Grpc.receiveMessage(call) {
    case Std.Core.Ok(m) -> match m { case Some(b) -> "MSG " + b.length.toString(); case None -> "END" }
    case Std.Core.Err(st) -> "ERR " + code(st).toString() + " " + st.message
  }
}

func stopJava(server: in JServer): Unit {
  val _ = server.shutdownNow()
}

test "pure-Lyric client: a client-streaming call to grpc-java is summed, small and larger than the window" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "Sum", bounded())
  assertTrue(sendOk(call, repeated(10, 1)), "first")
  assertTrue(sendOk(call, repeated(300000, 2)), "second")
  match Grpc.finishClientStream(call) {
    case Std.Core.Ok(r) -> assertEqual(text(r), "2:300010", "response")
    case Std.Core.Err(st) -> assertTrue(false, "finish: " + st.message)
  }
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: callClientStreaming, and an empty request stream, against grpc-java" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val requests: slice[slice[Byte]] = [repeated(3, 0), repeated(70000, 1), repeated(7, 2)]
  match Grpc.callClientStreaming(ch, "test.Stream", "Sum", requests, bounded()) {
    case Std.Core.Ok(r) -> assertEqual(text(r), "3:70010", "response")
    case Std.Core.Err(st) -> assertTrue(false, "failed: " + st.message)
  }
  val none: slice[slice[Byte]] = []
  match Grpc.callClientStreaming(ch, "test.Stream", "Sum", none, bounded()) {
    case Std.Core.Ok(r) -> assertEqual(text(r), "0:0", "empty")
    case Std.Core.Err(st) -> assertTrue(false, "empty failed: " + st.message)
  }
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: a status grpc-java fails the call with mid-stream is what the client reads" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "FailAfterTwo", bounded())
  var sentCount = 0
  var open = true
  while open and sentCount < 400 {
    open = sendOk(call, repeated(50000, sentCount))
    if open {
      sentCount = sentCount + 1
    }
  }
  assertFalse(open, "sending stopped when the server ended the call")
  match Grpc.finishClientStream(call) {
    case Std.Core.Ok(_) -> assertTrue(false, "finish succeeded")
    case Std.Core.Err(st) -> {
      assertEqualInt(code(st), 9, "FAILED_PRECONDITION: " + st.message)
      assertTrue(Str.contains(st.message, "two is enough"), "its message: " + st.message)
    }
  }
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: a bidirectional echo with grpc-java, in turn, then the half-close ends it" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "Echo", bounded())
  var i = 0
  while i < 20 {
    val m = repeated(5 + i * 1000, i)
    assertTrue(sendOk(call, m), "send " + i.toString())
    match Grpc.receiveMessage(call) {
      case Std.Core.Ok(r) -> match r {
        case Some(b) -> assertTrue(sameBytes(b, m), "echo " + i.toString())
        case None -> assertTrue(false, "echo " + i.toString() + " missing")
      }
      case Std.Core.Err(st) -> assertTrue(false, "read " + i.toString() + ": " + st.message)
    }
    i = i + 1
  }
  Grpc.halfClose(call)
  assertEqual(readText(call), "END", "clean end")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: a sender thread and the reader run together against grpc-java, 4 MB each way" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "Echo", bounded())
  val done = newSem(0)
  startTask(
    { ->
      runGuarded(
        { ->
          var i = 0
          while i < 200 {
            val _ = Grpc.sendMessage(call, repeated(20000, i))
            i = i + 1
          }
          Grpc.halfClose(call)
          semPost(done)
        },
        { _ -> semPost(done) }
      )
    }
  )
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
      case Std.Core.Err(_) -> {
        intact = false
        ended = true
      }
    }
  }
  semWait(done)
  assertEqualInt(i, 200, "messages received")
  assertTrue(intact, "contents and order intact")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: grpc-java answers after the client half-closed" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "AnswerAfterEnd", bounded())
  var i = 0
  while i < 3 {
    assertTrue(sendOk(call, repeated(10, i)), "send " + i.toString())
    i = i + 1
  }
  Grpc.halfClose(call)
  assertEqual(readText(call), "MSG 7", "total:3")
  assertEqual(readText(call), "END", "then the end")
  Grpc.closeCall(call)
  Grpc.closeChannel(ch)
  stopJava(server)
}

test "pure-Lyric client: a client deadline ends an idle call to grpc-java, and a cancel reaches its request observer" {
  val server = startJavaServer()
  val ch = lyricChannel(server)
  val call = lyricCall(ch, "Idle", Grpc.withTimeout(Grpc.defaultOptions(), 400))
  assertTrue(sendOk(call, repeated(10, 0)), "one message")
  val first = readText(call)
  assertTrue(Str.startsWith(first, "ERR 4 "), "DEADLINE_EXCEEDED: " + first)
  Grpc.closeCall(call)
  assertTrue(waitFor(3000, { -> probe.javaCancelled }), "grpc-java's request observer saw the call end")
  resetProbe()
  val second = lyricCall(ch, "Idle", bounded())
  assertTrue(sendOk(second, repeated(10, 0)), "one message")
  sleepMillis(200)
  Grpc.cancelCall(second)
  assertTrue(Str.startsWith(readText(second), "ERR 1 "), "CANCELLED on the client")
  assertTrue(waitFor(3000, { -> probe.javaCancelled }), "and grpc-java saw the cancel")
  Grpc.closeCall(second)
  Grpc.closeChannel(ch)
  stopJava(server)
}

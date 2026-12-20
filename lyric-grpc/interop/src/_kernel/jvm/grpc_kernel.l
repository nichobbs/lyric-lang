//! Grpc.Interop.Jvm — the grpc-java SDK client, an independent peer for the
//! interop tests (docs/72 slice 10, D806). Not part of lyric-grpc.
//!
//! Mirrors `Grpc.Interop.Net`: a pass-through `byte[]` marshaller over
//! `io.grpc.MethodDescriptor`, `io.grpc.stub.ClientCalls` for unary and
//! server-streaming calls, and an `io.grpc.ManagedChannel` registry keyed by
//! the `Int` handle `netOpenChannel` returns. Every binding is
//! an `extern type` plus JVM auto-FFI (descriptors resolved from the grpc-java
//! JARs at compile time); there is no `extern package` block here — that form
//! has no lowering on any target (decision D281).
//!
//! `Grpc.Server` (lyric-grpc) is the server under test; this client is the
//! independent peer that drives it. Only active on `--target jvm`.
//! See docs/14-native-stdlib-plan.md for the kernel boundary contract.
@cfg(target = "jvm")
@io
package Grpc.Interop.Jvm

import Grpc.Types
import Std.Core
import Std.Collections
import Std.String as Str
import Std.Encoding

// ─── Opaque JVM types ─────────────────────────────────────────────────────────
extern type JObject = "java.lang.Object"

extern type JInputStream = "java.io.InputStream"

extern type JManagedChannel = "io.grpc.ManagedChannel"

extern type JManagedChannelBuilder = "io.grpc.ManagedChannelBuilder"

extern type JMethodDescriptor = "io.grpc.MethodDescriptor"

extern type JMethodDescriptorBuilder = "io.grpc.MethodDescriptor$Builder"

extern type JMarshaller = "io.grpc.MethodDescriptor$Marshaller"

extern type JMethodType = "io.grpc.MethodDescriptor$MethodType"

extern type JClientCalls = "io.grpc.stub.ClientCalls"

extern type JClientCall = "io.grpc.ClientCall"

extern type JCallOptions = "io.grpc.CallOptions"

extern type JTimeUnit = "java.util.concurrent.TimeUnit"

extern type JIterator = "java.util.Iterator"

extern type JMetadata = "io.grpc.Metadata"

extern type JMetadataKey = "io.grpc.Metadata$Key"

extern type JClientInterceptor = "io.grpc.ClientInterceptor"

extern type JMetadataUtils = "io.grpc.stub.MetadataUtils"

extern type JChannel = "io.grpc.Channel"

extern type JList = "java.util.List"

extern type JThrowable = "java.lang.Throwable"

extern type JCollections = "java.util.Collections"

extern type JNettyChannelBuilder = "io.grpc.netty.shaded.io.grpc.netty.NettyChannelBuilder"

extern type JGrpcSslContexts = "io.grpc.netty.shaded.io.grpc.netty.GrpcSslContexts"

extern type JSslContextBuilder = "io.grpc.netty.shaded.io.netty.handler.ssl.SslContextBuilder"

extern type JSslContext = "io.grpc.netty.shaded.io.netty.handler.ssl.SslContext"

// ─── Pass-through marshaller ─────────────────────────────────────────────────
// `MethodDescriptor.Marshaller<InputStream>`: the message type is the
// serialized stream itself, so the marshaller moves no bytes. The library
// hands callers raw protobuf bytes (compose with `lyric-proto`); the
// bytes-to-stream and stream-to-bytes conversions happen in ordinary
// functions below, because an `impl` method whose own parameter is a
// `slice[Byte]` is lowered against the real `byte[]` while the rest of the
// backend treats a slice as `Object[]`. `Marshaller<T>` erases `T` to
// `Object`, so these methods rely on the synthetic bridge the JVM backend
// emits for an extern-interface impl.
extern type JByteArrayInputStream = "java.io.ByteArrayInputStream"

func bytesToStream(bytes: in slice[Byte]): JInputStream {
  JByteArrayInputStream.new(bytes)
}

func streamToBytes(stream: in JInputStream): slice[Byte] {
  stream.readAllBytes()
}

/// A response stream is only valid while `parse` runs, so it is drained into
/// a fresh stream the caller reads afterwards.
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

// ─── Registries ───────────────────────────────────────────────────────────────
// `JvmConcurrentDict`, not `ConcurrentDict`: this file and `net/grpc_kernel.l`
// are alternative sources for one package, and a same-named `extern type`
// bound to different host classes in each leaks across (#5443).
extern type JvmConcurrentDict[K, V] = "java.util.concurrent.ConcurrentHashMap"

@externTarget("java.util.concurrent.ConcurrentHashMap.<init>")
func newConcurrentDict[K, V](): JvmConcurrentDict[K, V] = ()

func cdTryGetValue[K, V](dict: in JvmConcurrentDict[K, V], key: in K, value: out V): Bool {
  value = dict.get(key)
  dict.containsKey(key)
}

func cdPut[K, V](dict: in JvmConcurrentDict[K, V], key: in K, value: in V): Unit {
  val _ = dict.put(key, value)
}

/// Claim and remove `key`'s entry. `ConcurrentHashMap.remove` returns null for
/// a missing key and Lyric has no null test for an extern value, so the
/// membership check and the removal share one lock: of two threads closing the
/// same handle, exactly one claims the entry.
func cdRemove[K, V](dict: in JvmConcurrentDict[K, V], key: in K, value: out V): Bool {
  registryLock.lock()
  defer {
    registryLock.unlock()
  }
  if dict.containsKey(key) {
    value = dict.remove(key)
    true
  } else {
    false
  }
}

extern type JLock = "java.util.concurrent.locks.ReentrantLock"

@externTarget("java.util.concurrent.locks.ReentrantLock.<init>")
func newLock(): JLock = ()

val registryLock: JLock = newLock()

extern type JAtomicInteger = "java.util.concurrent.atomic.AtomicInteger"

val handleCounter: JAtomicInteger = JAtomicInteger.new(0)

func nextHandleId(): Int {
  handleCounter.incrementAndGet()
}

val channelRegistry: JvmConcurrentDict[String, JManagedChannel] = newConcurrentDict[String, JManagedChannel]()

/// A live server-streaming call: the `ClientCall` (to cancel it) and the
/// blocking iterator over its responses.
ref record StreamState {
  call: JClientCall
  responses: JIterator
}

val streamRegistry: JvmConcurrentDict[String, StreamState] = newConcurrentDict[String, StreamState]()

// ─── Client: channel lifecycle ────────────────────────────────────────────────
@externStatic
@externTarget("io.grpc.ManagedChannelBuilder.forTarget")
func channelBuilderForTarget(target: in String): JManagedChannelBuilder = ()

/// Open a channel to `address` (`http://host:port` = plaintext,
/// `https://host:port` = TLS). Like `GrpcChannel.ForAddress` on .NET this is
/// lazy: the connection is made by the first RPC, so only a malformed address
/// fails here.
pub func netOpenChannel(address: in String): Result[Int, String] {
  match Types.parseAddress(address) {
    case Err(msg) -> Err(msg)
    case Ok(parsed) -> {
      try {
        val builder = channelBuilderForTarget(parsed.authority)
        if not parsed.secure {
          val _ = builder.usePlaintext()
        }
        val ch = builder.build()
        val id = nextHandleId()
        cdPut(channelRegistry, id.toString(), ch)
        Std.Core.Ok(id)
      } catch Bug as b {
        Err(b.message)
      }
    }
  }
}

@externStatic
@externTarget("io.grpc.netty.shaded.io.grpc.netty.NettyChannelBuilder.forTarget")
func nettyChannelBuilderForTarget(target: in String): JNettyChannelBuilder = ()

func pemStream(pem: in String): JInputStream {
  JByteArrayInputStream.new(encodeUtf8(pem))
}

/// A client `SslContext`: `caPem` pins the trusted CA (empty: the JDK default
/// trust store), `certPem` and `keyPem` are a client identity (both empty: none).
func clientSslContext(caPem: in String, certPem: in String, keyPem: in String): JSslContext {
  val b: JSslContextBuilder = JGrpcSslContexts.forClient()
  if caPem.length > 0 {
    val _ = b.trustManager(pemStream(caPem))
  }
  if certPem.length > 0 {
    val _ = b.keyManager(pemStream(certPem), pemStream(keyPem))
  }
  b.build()
}

/// Open a TLS channel to an `https://host:port` address, grpc-java's counterpart
/// of `Grpc.openChannelWith` with `TlsTrustExclusive(caPem)` and an optional
/// client identity (the ALPN `h2` negotiation and the hostname check are
/// grpc-netty's own). Lazy like `netOpenChannel`.
pub func netOpenChannelTls(
  address: in String, caPem: in String, clientCertPem: in String, clientKeyPem: in String
): Result[Int, String] {
  match Types.parseAddress(address) {
    case Err(msg) -> Err(msg)
    case Ok(parsed) -> {
      try {
        val builder = nettyChannelBuilderForTarget(parsed.authority)
        val _ = builder.sslContext(clientSslContext(caPem, clientCertPem, clientKeyPem))
        val ch = builder.build()
        val id = nextHandleId()
        cdPut(channelRegistry, id.toString(), ch)
        Std.Core.Ok(id)
      } catch Bug as b {
        Err(b.message)
      }
    }
  }
}

/// Shut the channel down. A double close, or a handle from another run, is a
/// no-op (the registry lookup misses).
pub func netCloseChannel(channel: in Int): Unit {
  var ch: JManagedChannel = default()
  if cdRemove(channelRegistry, channel.toString(), ch) {
    val _ = ch.shutdownNow()
  }
}

func tryLookupChannel(channel: in Int, ch: out JManagedChannel): Bool {
  cdTryGetValue(channelRegistry, channel.toString(), ch)
}

// ─── Call plumbing ────────────────────────────────────────────────────────────
@externStatic
@externTarget("io.grpc.MethodDescriptor.newBuilder")
func methodDescriptorBuilder(req: in JMarshaller, resp: in JMarshaller): JMethodDescriptorBuilder = ()

@externStatic
@externTarget("io.grpc.MethodDescriptor.generateFullMethodName")
func fullMethodName(service: in String, method: in String): String = ()

func buildMethod(service: in String, method: in String, kind: in JMethodType): JMethodDescriptor {
  val marshaller: JMarshaller = StreamMarshaller(tag = 0)
  val b = methodDescriptorBuilder(marshaller, marshaller)
  val _ = b.setType(kind)
  val _ = b.setFullMethodName(fullMethodName(service, method))
  b.build()
}

func callOptionsFor(timeoutMs: in Int): JCallOptions {
  if timeoutMs > 0 {
    JCallOptions.DEFAULT.withDeadlineAfter(timeoutMs.toLong(), JTimeUnit.MILLISECONDS)
  } else {
    JCallOptions.DEFAULT
  }
}

@externStatic
@externTarget("io.grpc.ClientInterceptors.intercept")
func interceptChannel(ch: in JManagedChannel, interceptors: in JList): JChannel = ()

func attachMetadata(channel: in JManagedChannel, metadata: in String): JChannel {
  val entries = Types.decodeMetadata(metadata)
  if entries.length == 0 {
    return interceptChannel(channel, JCollections.emptyList())
  }
  val md = JMetadata.new()
  for e in entries {
    if Str.endsWith(e.key, "-bin") {
      val key = JMetadataKey.of(e.key, JMetadata.BINARY_BYTE_MARSHALLER)
      md.put(key, encodeUtf8(e.value))
    } else {
      val key = JMetadataKey.of(e.key, JMetadata.ASCII_STRING_MARSHALLER)
      md.put(key, e.value)
    }
  }
  val interceptor = JMetadataUtils.newAttachHeadersInterceptor(md)
  interceptChannel(channel, JCollections.singletonList(interceptor))
}

func blockingUnaryCall(ch: in JChannel, m: in JMethodDescriptor, o: in JCallOptions, req: in JInputStream): JInputStream {
  JClientCalls.blockingUnaryCall(ch, m, o, req)
}

func blockingServerStreamingCall(call: in JClientCall, req: in JInputStream): JIterator {
  JClientCalls.blockingServerStreamingCall(call, req)
}

/// Unary RPC. `service`/`method` are the proto names (`pkg.Service`,
/// `Method`); a `timeoutMs` of 0 means no deadline.
pub func netCallUnary(
  channel: in Int,
  service: in String,
  method: in String,
  payload: in slice[Byte],
  timeoutMs: in Int,
  metadata: in String,
): Result[slice[Byte], GrpcStatus] {
  var ch: JManagedChannel = default()
  if not tryLookupChannel(channel, ch) {
    return Err(GrpcStatus(code = GrpcStatusCode.FailedPrecondition, message = "gRPC channel is closed"))
  }
  try {
    val m = buildMethod(service, method, JMethodType.UNARY)
    Std.Core.Ok(
      streamToBytes(blockingUnaryCall(attachMetadata(ch, metadata), m, callOptionsFor(timeoutMs), bytesToStream(payload)))
    )
  } catch Bug as b {
    Err(statusFromException(b.typeName, b.message))
  }
}

// ─── Client: server-streaming calls ───────────────────────────────────────────
pub func netOpenServerStream(
  channel: in Int,
  service: in String,
  method: in String,
  payload: in slice[Byte],
  timeoutMs: in Int,
  metadata: in String,
): Result[Int, GrpcStatus] {
  var ch: JManagedChannel = default()
  if not tryLookupChannel(channel, ch) {
    return Err(GrpcStatus(code = GrpcStatusCode.FailedPrecondition, message = "gRPC channel is closed"))
  }
  try {
    val m = buildMethod(service, method, JMethodType.SERVER_STREAMING)
    val call = attachMetadata(ch, metadata).newCall(m, callOptionsFor(timeoutMs))
    val responses = blockingServerStreamingCall(call, bytesToStream(payload))
    val id = nextHandleId()
    cdPut(streamRegistry, id.toString(), StreamState(call = call, responses = responses))
    Std.Core.Ok(id)
  } catch Bug as b {
    Err(statusFromException(b.typeName, b.message))
  }
}

/// Next message: `Ok(Some(bytes))`, `Ok(None)` at end of stream, `Err(status)`
/// when the call failed. A closed or unknown stream reads as end of stream.
pub func netNextStreamMessage(stream: in Int): Result[Option[slice[Byte]], GrpcStatus] {
  var state: StreamState = default()
  if not cdTryGetValue(streamRegistry, stream.toString(), state) {
    return Std.Core.Ok(None)
  }
  try {
    if state.responses.hasNext() {
      Std.Core.Ok(Some(value = streamToBytes(nextMessage(state.responses))))
    } else {
      Std.Core.Ok(None)
    }
  } catch Bug as b {
    Err(statusFromException(b.typeName, b.message))
  }
}

func nextMessage(it: in JIterator): JInputStream {
  it.next()
}

/// Cancel the call if it is still running and drop it. Closing twice, or a
/// stream from another run, is a no-op.
pub func netCloseStream(stream: in Int): Unit {
  var state: StreamState = default()
  if cdRemove(streamRegistry, stream.toString(), state) {
    val noCause: JThrowable = default()
    state.call.cancel("stream closed by client", noCause)
  }
}

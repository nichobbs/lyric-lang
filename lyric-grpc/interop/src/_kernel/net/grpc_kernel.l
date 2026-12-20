//! Grpc.Interop.Net — the Grpc.Net.Client SDK client, an independent peer for
//! the interop tests (docs/72 slice 10, D806). Not part of lyric-grpc.
//!
//! Real, and covered by `tests/server_interop_dotnet_tests.l` against an in-process
//! gRPC server:
//!   netOpenChannel / netCloseChannel                 — channel lifecycle
//!     (`GrpcChannel.ForAddress` / `.Dispose`, registry-keyed like
//!     `lyric-mq`/`lyric-ws`/`lyric-jobs`)
//!   netCallUnary                                     — unary RPC
//!     (`CallInvoker.BlockingUnaryCall<byte[],byte[]>`)
//!   netOpenServerStream / netNextStreamMessage /
//!     netCloseStream                                 — server streaming
//!     (`AsyncServerStreamingCall<byte[]>`, `IAsyncStreamReader<byte[]>`)
//!
//! Every binding is an `extern type` plus `@externTarget` auto-FFI resolved
//! from the NuGet reference assemblies; there is no `extern package` block
//! (that form has no lowering on any target, decision D281). Payloads are raw
//! `byte[]` through a pass-through `Marshaller<byte[]>`, so no message type is
//! generated: compose with `lyric-proto`. These bindings needed the MSIL
//! backend to bind a closed generic whose type argument is an array
//! (`Marshaller`1[System.Byte[]]`), a closed generic nested in another, and a
//! generic method (`BlockingUnaryCall<TReq,TResp>`) whose type arguments the
//! wrapper's array types pin (#6581 and its follow-ups).
//!
//! `Grpc.Server` (lyric-grpc) is the server under test; this client is the
//! independent peer that drives it. Only active on `--target dotnet`.
//! See docs/14-native-stdlib-plan.md for the kernel boundary contract.
@cfg(target = "dotnet")
@io
package Grpc.Interop.Net

import Grpc.Types
import Std.Core
import Std.TlsHost
import Std.Encoding

// ─── Opaque .NET types ────────────────────────────────────────────────────────
extern type NetGrpcChannel = "Grpc.Net.Client.GrpcChannel"

extern type NetGrpcChannelOptions = "Grpc.Net.Client.GrpcChannelOptions"

extern type NetHttpClientHandler = "System.Net.Http.HttpClientHandler"

extern type NetHttpRequestMessage = "System.Net.Http.HttpRequestMessage"

extern type NetHttpMessageHandler = "System.Net.Http.HttpMessageHandler"

extern type NetX509CertificateCollection = "System.Security.Cryptography.X509Certificates.X509CertificateCollection"

extern type NetX509Certificate2Collection = "System.Security.Cryptography.X509Certificates.X509Certificate2Collection"

extern type NetX509Chain = "System.Security.Cryptography.X509Certificates.X509Chain"

extern type NetX509ChainPolicy = "System.Security.Cryptography.X509Certificates.X509ChainPolicy"

extern type NetX509ChainTrustMode = "System.Security.Cryptography.X509Certificates.X509ChainTrustMode"

extern type NetX509RevocationMode = "System.Security.Cryptography.X509Certificates.X509RevocationMode"

extern type NetSslPolicyErrors = "System.Net.Security.SslPolicyErrors"

extern type NetGrpcStream = "System.Collections.Generic.IAsyncEnumerator`1[System.Byte[]]"

// ─── Client: channel lifecycle ────────────────────────────────────────────────
// `GrpcChannel.ForAddress` has two same-arity overloads (`string` and `Uri`);
// the self-hosted MSIL backend's plain extern-target resolver binds the
// `string` overload correctly here (verified against the emitted MemberRef
// signature: `(string) : GrpcChannel`), unlike the generic-declaring-type
// path `Marshaller`1`..ctor` below hits (see the long comment on
// `netCallUnary`) — this one is a non-generic declaring type with an
// ordinary (non-delegate) parameter, so it never touches that code path.
@axiom("Grpc.Net.Client.GrpcChannel.ForAddress(string) conforms to its documented NuGet contract")
@externStatic
@externTarget("Grpc.Net.Client.GrpcChannel.ForAddress")
func grpcChannelForAddress(address: in String): NetGrpcChannel = ()

@externInstance
@externTarget("Grpc.Net.Client.GrpcChannel.Dispose")
func grpcChannelDispose(ch: in NetGrpcChannel): Unit = ()

// Live channels live in a `ConcurrentDictionary` keyed by the `Int` handle
// `netOpenChannel` returns. Its type is spelled out per instantiation
// (`<Int, GrpcChannel>`) rather than through a generic helper: a `Map` or a
// second generic instantiation in this file mis-specialized at runtime (the
// self-hosted backend gap #6580 recorded, and bisected here).
extern type NetGrpcChannelDict = "System.Collections.Concurrent.ConcurrentDictionary`2[System.Int32,Grpc.Net.Client.GrpcChannel]"

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2..ctor")
func newChannelDict(): NetGrpcChannelDict = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryAdd")
func channelDictTryAdd(dict: in NetGrpcChannelDict, key: in Int, value: in NetGrpcChannel): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryGetValue")
func channelDictTryGet(dict: in NetGrpcChannelDict, key: in Int, value: out NetGrpcChannel): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryRemove")
func channelDictTryRemove(dict: in NetGrpcChannelDict, key: in Int, value: out NetGrpcChannel): Bool = ()

// Guards `channelHandleCounter`'s read-modify-write below — the identical
// `monitorEnter`/`monitorExit` idiom `lyric-ws`/`lyric-jobs`/`lyric-mq`
// kernels already use for their own `HandleCounter` (#6584: an earlier
// version of this file left the increment unguarded, letting two
// concurrent `Grpc.openChannel` calls compute the same id and alias one
// caller's channel onto the other's handle).
@axiom("System.Threading.Monitor.Enter — acquires an exclusive lock on obj")
@externStatic
@externTarget("System.Threading.Monitor.Enter")
func monitorEnter[T](obj: in T): Unit = ()

@axiom("System.Threading.Monitor.Exit — releases an exclusive lock on obj")
@externStatic
@externTarget("System.Threading.Monitor.Exit")
func monitorExit[T](obj: in T): Unit = ()

// Live `Grpc.Net.Client.GrpcChannel` objects, keyed by the counter-issued id
// `netOpenChannel` returns.
val channelRegistry: NetGrpcChannelDict = newChannelDict()

ref record ChannelHandleCounter {
  var next: Int = 0
}

val channelHandleCounter: ChannelHandleCounter = ChannelHandleCounter()

func nextStreamHandleId(): Int {
  monitorEnter(channelHandleCounter)
  channelHandleCounter.next = channelHandleCounter.next + 1
  val id = channelHandleCounter.next
  monitorExit(channelHandleCounter)
  id
}

func nextChannelHandleId(): Int {
  monitorEnter(channelHandleCounter)
  channelHandleCounter.next = channelHandleCounter.next + 1
  val id = channelHandleCounter.next
  monitorExit(channelHandleCounter)
  id
}

/// Open an HTTP/2 channel to `address`.  `GrpcChannel.ForAddress` is lazy —
/// it validates and parses `address` synchronously (the only way this call
/// fails) but does not dial the network until the first RPC or an explicit
/// `ConnectAsync`, so a malformed address is the only Err case reachable
/// from this function today.
pub func netOpenChannel(address: in String): Result[Int, String] {
  try {
    val ch = grpcChannelForAddress(address)
    val id = nextChannelHandleId()
    val _ = channelDictTryAdd(channelRegistry, id, ch)
    Std.Core.Ok(id)
  } catch Bug as b {
    Err(b.message)
  }
}

// ─── Client: TLS channels ─────────────────────────────────────────────────────
// `GrpcChannelOptions.HttpHandler` carries the TLS configuration. The handler
// is an `HttpClientHandler`, not a `SocketsHttpHandler`: its validation
// callback is a plain `Func`, which the delegate bridge can build
// (`Std.HttpHost` documents why `SslClientAuthenticationOptions` cannot be used).
@externTarget("Grpc.Net.Client.GrpcChannelOptions..ctor")
func newChannelOptions(): NetGrpcChannelOptions = ()

@externInstance
@externTarget("Grpc.Net.Client.GrpcChannelOptions.set_HttpHandler")
func channelOptionsSetHandler(o: in NetGrpcChannelOptions, h: in NetHttpMessageHandler): Unit = ()

@externTarget("System.Net.Http.HttpClientHandler..ctor")
func newHandler(): NetHttpClientHandler = ()

@externInstance
@externTarget("System.Net.Http.HttpClientHandler.set_ServerCertificateCustomValidationCallback")
func handlerSetValidationCallback(
  h: in NetHttpClientHandler,
  cb: in (NetHttpRequestMessage, Std.TlsHost.CertHandle, NetX509Chain, NetSslPolicyErrors) -> Bool,
): Unit = ()

@axiom("Grpc.Net.Client.GrpcChannel.ForAddress(string, GrpcChannelOptions) conforms to its documented NuGet contract")
@externStatic
@externTarget("Grpc.Net.Client.GrpcChannel.ForAddress")
func grpcChannelForAddressWith(address: in String, o: in NetGrpcChannelOptions): NetGrpcChannel = ()

func handlerClientCertificates(h: in NetHttpClientHandler): NetX509CertificateCollection {
  h.ClientCertificates
}

func certCollectionAdd(c: in NetX509CertificateCollection, cert: in Std.TlsHost.CertHandle): Int {
  c.Add(cert)
}

func x2CollectionAdd(c: in NetX509Certificate2Collection, cert: in Std.TlsHost.CertHandle): Int {
  c.Add(cert)
}

func newX509Chain(): NetX509Chain {
  NetX509Chain.new()
}

func chainPolicyOf(c: in NetX509Chain): NetX509ChainPolicy {
  c.ChainPolicy
}

func chainPolicySetTrustMode(p: in NetX509ChainPolicy, m: in NetX509ChainTrustMode): Unit {
  p.TrustMode = m
}

func chainPolicySetRevocationMode(p: in NetX509ChainPolicy, m: in NetX509RevocationMode): Unit {
  p.RevocationMode = m
}

func chainPolicyCustomTrustStoreOf(p: in NetX509ChainPolicy): NetX509Certificate2Collection {
  p.CustomTrustStore
}

func chainBuild(c: in NetX509Chain, cert: in Std.TlsHost.CertHandle): Bool {
  c.Build(cert)
}

func chainDispose(c: in NetX509Chain): Unit {
  c.Dispose()
}

func sslPolicyErrorsNone(): NetSslPolicyErrors {
  NetSslPolicyErrors.None
}

func sslPolicyErrorsChainErrorsOnly(): NetSslPolicyErrors {
  NetSslPolicyErrors.RemoteCertificateChainErrors
}

/// Is `cert` valid against ONLY `ca` (the platform trust store is not consulted)?
func chainsToCa(cert: in Std.TlsHost.CertHandle, ca: in Std.TlsHost.CertHandle): Bool {
  val chain = newX509Chain()
  defer {
    chainDispose(chain)
  }
  val policy = chainPolicyOf(chain)
  chainPolicySetTrustMode(policy, NetX509ChainTrustMode.CustomRootTrust)
  chainPolicySetRevocationMode(policy, NetX509RevocationMode.NoCheck)
  val _ = x2CollectionAdd(chainPolicyCustomTrustStoreOf(policy), ca)
  chainBuild(chain, cert)
}

func loadErrorMessage(e: in Std.TlsHost.HostLoadError): String {
  match e {
    case Std.TlsHost.HostMalformed(message) -> message
    case Std.TlsHost.HostMismatch(message) -> message
  }
}

func loadCert(pem: in String): Std.TlsHost.CertHandle {
  match Std.TlsHost.hostCertFromPemBytes(encodeUtf8(pem)) {
    case Std.Core.Ok(c) -> c
    case Std.Core.Err(e) -> panic("test CA: " + loadErrorMessage(e))
  }
}

/// Open a TLS channel to an `https://host:port` address, the Grpc.Net.Client
/// counterpart of `Grpc.openChannelWith` with `TlsTrustExclusive(caPem)` and an
/// optional client identity. `caPem` pins the only trusted CA, and the hostname
/// check stays on: a certificate that chains to the CA but names another host
/// is refused. An empty `caPem` keeps the platform trust store.
pub func netOpenChannelTls(
  address: in String, caPem: in String, clientCertPem: in String, clientKeyPem: in String
): Result[Int, String] {
  try {
    val handler = newHandler()
    if clientCertPem.length > 0 {
      match Std.TlsHost.hostIdentityFromPemBytes(encodeUtf8(clientCertPem), encodeUtf8(clientKeyPem)) {
        case Std.Core.Ok(id) -> {
          val _ = certCollectionAdd(handlerClientCertificates(handler), id)
        }
        case Std.Core.Err(e) -> {
          return Err("client identity: " + loadErrorMessage(e))
        }
      }
    }
    if caPem.length > 0 {
      val ca = loadCert(caPem)
      handlerSetValidationCallback(
        handler,
        { request: NetHttpRequestMessage, cert: Std.TlsHost.CertHandle, chain: NetX509Chain, errors: NetSslPolicyErrors ->
          if errors == sslPolicyErrorsNone() {
            true
          } else {
            if errors == sslPolicyErrorsChainErrorsOnly() {
              chainsToCa(cert, ca)
            } else {
              false
            }
          }
        }
      )
    }
    val options = newChannelOptions()
    channelOptionsSetHandler(options, handler)
    val ch = grpcChannelForAddressWith(address, options)
    val id = nextChannelHandleId()
    val _ = channelDictTryAdd(channelRegistry, id, ch)
    Std.Core.Ok(id)
  } catch Bug as b {
    Err(b.message)
  }
}

/// Close the channel and release all pooled HTTP/2 connections.  A double
/// close or a handle from a different process/run is a silent no-op (the
/// registry lookup simply misses) rather than a panic — mirrors the
/// `lyric-mq`/`lyric-ws` handle-registry kernels' behavior for the same
/// int-keyed-registry idiom.
///
/// Pops the entry via `TryRemove` before disposing, rather than
/// `TryGetValue` then dispose then `TryRemove`: the get-then-dispose-then-
/// remove order left a window where two threads racing to close the same
/// handle could both pass the `TryGetValue` check and both call `Dispose`
/// on the same `NetGrpcChannel`. `TryRemove` atomically claims the entry,
/// so only one of the two ever proceeds to `Dispose`.
pub func netCloseChannel(channel: in Int): Unit {
  val id = channel
  var ch: NetGrpcChannel = default()
  if channelDictTryRemove(channelRegistry, id, ch) {
    grpcChannelDispose(ch)
  }
}

// ─── Client: unary calls ──────────────────────────────────────────────────────
// Bound against `Grpc.Core.Api` 2.65.0 with a pass-through `byte[]` marshaller:
// the library hands the caller raw protobuf bytes (compose with `lyric-proto`),
// so no message type is ever generated. `Marshaller`1`'s constructor takes a
// closed-generic `Func` delegate and `CallInvoker.BlockingUnaryCall` is a
// generic method; the MSIL backend binds both since #6581 (#6981).
extern type NetCallInvoker = "Grpc.Core.CallInvoker"

extern type NetMarshaller = "Grpc.Core.Marshaller`1[System.Byte[]]"

extern type NetMethod = "Grpc.Core.Method`2[System.Byte[],System.Byte[]]"

extern type NetMethodType = "Grpc.Core.MethodType"

extern type NetCallOptions = "Grpc.Core.CallOptions"

extern type NetMetadata = "Grpc.Core.Metadata"

extern type NetDateTime = "System.DateTime"

@externInstance
@externTarget("Grpc.Net.Client.GrpcChannel.CreateCallInvoker")
func channelCreateCallInvoker(ch: in NetGrpcChannel): NetCallInvoker = ()

@externTarget("Grpc.Core.Marshaller`1..ctor")
func newMarshaller(
  serializer: in (slice[Byte]) -> slice[Byte], deserializer: in (slice[Byte]) -> slice[Byte]
): NetMarshaller = ()

@externTarget("Grpc.Core.Method`2..ctor")
func newMethod(
  kind: in NetMethodType,
  service: in String,
  name: in String,
  req: in NetMarshaller,
  resp: in NetMarshaller,
): NetMethod = ()

@externTarget("Grpc.Core.MethodType.Unary")
func methodTypeUnary(): NetMethodType = ()

@externTarget("Grpc.Core.MethodType.ServerStreaming")
func methodTypeServerStreaming(): NetMethodType = ()

@externTarget("Grpc.Core.Metadata..ctor")
func newMetadata(): NetMetadata = ()

@externInstance
@externTarget("Grpc.Core.Metadata.Add")
func metadataAdd(m: in NetMetadata, key: in String, value: in String): Unit = ()

@externInstance
@externTarget("Grpc.Core.CallOptions.WithHeaders")
func callOptionsWithHeaders(o: in NetCallOptions, headers: in NetMetadata): NetCallOptions = ()

@externInstance
@externTarget("Grpc.Core.CallOptions.WithDeadline")
func callOptionsWithDeadline(o: in NetCallOptions, deadline: in NetDateTime): NetCallOptions = ()

@externStatic
@externTarget("System.DateTime.get_UtcNow")
func dateTimeUtcNow(): NetDateTime = ()

@externInstance
@externTarget("System.DateTime.AddMilliseconds")
func dateTimeAddMillis(d: in NetDateTime, ms: in Double): NetDateTime = ()

@externInstance
@externTarget("Grpc.Core.CallInvoker.BlockingUnaryCall")
func invokerBlockingUnary(
  inv: in NetCallInvoker,
  m: in NetMethod,
  host: in String,
  o: in NetCallOptions,
  req: in slice[Byte],
): slice[Byte] = ()

func newByteMarshaller(): NetMarshaller {
  newMarshaller({ b: slice[Byte] -> b }, { b: slice[Byte] -> b })
}

func buildCallOptions(timeoutMs: in Int, metadata: in String): NetCallOptions {
  var o: NetCallOptions = default()
  val entries = Types.decodeMetadata(metadata)
  if entries.length > 0 {
    val md = newMetadata()
    for e in entries {
      metadataAdd(md, e.key, e.value)
    }
    o = callOptionsWithHeaders(o, md)
  }
  if timeoutMs > 0 {
    o = callOptionsWithDeadline(o, dateTimeAddMillis(dateTimeUtcNow(), timeoutMs.toDouble()))
  }
  o
}

func lookupChannel(channel: in Int): Option[NetGrpcChannel] {
  var ch: NetGrpcChannel = default()
  if channelDictTryGet(channelRegistry, channel, ch) {
    Some(value = ch)
  } else {
    None
  }
}

pub func netCallUnary(
  channel: in Int,
  service: in String,
  method: in String,
  payload: in slice[Byte],
  timeoutMs: in Int,
  metadata: in String,
): Result[slice[Byte], GrpcStatus] {
  match lookupChannel(channel) {
    case None -> Err(GrpcStatus(code = GrpcStatusCode.FailedPrecondition, message = "gRPC channel is closed"))
    case Some(ch) -> {
      try {
        val inv = channelCreateCallInvoker(ch)
        val m = newMethod(methodTypeUnary(), service, method, newByteMarshaller(), newByteMarshaller())
        Ok(invokerBlockingUnary(inv, m, "", buildCallOptions(timeoutMs, metadata), payload))
      } catch Bug as b {
        Err(statusFromException(b.typeName, b.message))
      }
    }
  }
}

// ─── Client: server-streaming calls ───────────────────────────────────────────
// `AsyncServerStreamingCall<byte[]>` owns the HTTP/2 stream; `ResponseStream`
// is its `IAsyncStreamReader<byte[]>`. Lyric's call model is synchronous, so
// each `MoveNext` task is waited on with `Task.Result`. The live call object
// lives in `streamRegistry`, keyed by the `Int` `netOpenServerStream` returns.
extern type NetServerStreamingCall = "Grpc.Core.AsyncServerStreamingCall`1[System.Byte[]]"

extern type NetStreamReader = "Grpc.Core.IAsyncStreamReader`1[System.Byte[]]"

extern type NetTaskOfBool = "System.Threading.Tasks.Task`1[System.Boolean]"

extern type NetCancellationToken = "System.Threading.CancellationToken"

extern type NetStreamDict = "System.Collections.Concurrent.ConcurrentDictionary`2[System.Int32,Grpc.Core.AsyncServerStreamingCall`1[System.Byte[]]]"

@externInstance
@externTarget("Grpc.Core.CallInvoker.AsyncServerStreamingCall")
func invokerServerStreaming(
  inv: in NetCallInvoker,
  m: in NetMethod,
  host: in String,
  o: in NetCallOptions,
  req: in slice[Byte],
): NetServerStreamingCall = ()

@externInstance
@externTarget("Grpc.Core.AsyncServerStreamingCall`1.get_ResponseStream")
func streamingCallResponseStream(c: in NetServerStreamingCall): NetStreamReader = ()

@externInstance
@externTarget("Grpc.Core.AsyncServerStreamingCall`1.Dispose")
func streamingCallDispose(c: in NetServerStreamingCall): Unit = ()

@externInstance
@externTarget("Grpc.Core.IAsyncStreamReader`1.MoveNext")
func readerMoveNext(r: in NetStreamReader, token: in NetCancellationToken): NetTaskOfBool = ()

@externInstance
@externTarget("Grpc.Core.IAsyncStreamReader`1.get_Current")
func readerCurrent(r: in NetStreamReader): slice[Byte] = ()

@externInstance
@externTarget("System.Threading.Tasks.Task`1.get_Result")
func taskOfBoolResult(t: in NetTaskOfBool): Bool = ()

@externTarget("System.Threading.CancellationToken.get_None")
func cancellationTokenNone(): NetCancellationToken = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2..ctor")
func newStreamDict(): NetStreamDict = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryAdd")
func streamDictTryAdd(dict: in NetStreamDict, key: in Int, value: in NetServerStreamingCall): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryGetValue")
func streamDictTryGet(dict: in NetStreamDict, key: in Int, value: out NetServerStreamingCall): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryRemove")
func streamDictTryRemove(dict: in NetStreamDict, key: in Int, value: out NetServerStreamingCall): Bool = ()

val streamRegistry: NetStreamDict = newStreamDict()

/// Open a server-streaming call. The request is sent immediately; messages
/// are read with `netNextStreamMessage`. A failure that only surfaces once
/// the first message is awaited (an unreachable server, a deadline) is
/// reported by that read, as in every gRPC client.
pub func netOpenServerStream(
  channel: in Int,
  service: in String,
  method: in String,
  payload: in slice[Byte],
  timeoutMs: in Int,
  metadata: in String,
): Result[Int, GrpcStatus] {
  match lookupChannel(channel) {
    case None -> Err(GrpcStatus(code = GrpcStatusCode.FailedPrecondition, message = "gRPC channel is closed"))
    case Some(ch) -> {
      try {
        val inv = channelCreateCallInvoker(ch)
        val m = newMethod(methodTypeServerStreaming(), service, method, newByteMarshaller(), newByteMarshaller())
        val call = invokerServerStreaming(inv, m, "", buildCallOptions(timeoutMs, metadata), payload)
        val id = nextStreamHandleId()
        val _ = streamDictTryAdd(streamRegistry, id, call)
        Ok(id)
      } catch Bug as b {
        Err(statusFromException(b.typeName, b.message))
      }
    }
  }
}

/// Read the next message: `Ok(Some(bytes))`, `Ok(None)` at end of stream, or
/// `Err(status)` when the call failed (the stream is then finished).
pub func netNextStreamMessage(stream: in Int): Result[Option[slice[Byte]], GrpcStatus] {
  var call: NetServerStreamingCall = default()
  if not streamDictTryGet(streamRegistry, stream, call) {
    return Ok(None)
  }
  try {
    val reader = streamingCallResponseStream(call)
    if taskOfBoolResult(readerMoveNext(reader, cancellationTokenNone())) {
      Ok(Some(value = readerCurrent(reader)))
    } else {
      Ok(None)
    }
  } catch Bug as b {
    Err(statusFromException(b.typeName, b.message))
  }
}

/// Cancel (if still running) and release the call. Closing twice, or a
/// stream from another run, is a no-op.
pub func netCloseStream(stream: in Int): Unit {
  var call: NetServerStreamingCall = default()
  if streamDictTryRemove(streamRegistry, stream, call) {
    streamingCallDispose(call)
  }
}

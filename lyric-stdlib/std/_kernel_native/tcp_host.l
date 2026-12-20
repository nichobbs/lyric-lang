//! std/_kernel_native/tcp_host.l - native-target TCP + client/server TLS
//! transport kernel for the sans-IO `Std.HttpEngine` (docs/61 §7, D128;
//! N9.2 of epic #5874 phase 5, issue #6103) and for `Std.HttpHost`'s
//! native client twin (N9.4, issue #6105).
//!
//! Mirrors the dotnet `_kernel/tcp_host.l` public surface —
//! `hostListen`/`hostConnect`/`hostStopListener`/`hostAccept`/
//! `hostAcceptTls`/`hostUpgradeServerTls`/`hostAlpn`/`hostRead`/
//! `hostWrite`/`hostClose`, plus the same `TcpError` cases — over the
//! `lyric_sock_*` / `lyric_tls_*` seam shipped in `lyric-rt/src/lyric_tls.c`
//! (N9.1, D-progress-703). This is the `_kernel_native/` boundary the
//! seam's own header anticipates (D-N-007: externs only here); the
//! Result-native shape below is a genuine port, NOT a line-for-line
//! translation of the dotnet twin's try/catch bodies (D-N-003: native has
//! no exceptions) — every fallible operation here is driven directly off
//! the seam's -1/NULL return values plus `lyric_tls_last_error`.
//!
//! **One divergence from that mirrored surface (issue #6883):** the
//! dotnet twin's `hostStopListener` still does stop-and-release in one
//! call. This file splits that into `hostStopListener` (signal only) +
//! `hostCloseListener` (release only) — see `hostStopListener`'s own
//! doc comment for why. A caller porting code from the dotnet twin must
//! add the paired `hostCloseListener` call; the two are NOT
//! interchangeable single-call replacements for each other.
//!
//! **Client TLS (`hostConnectTls`/`hostUpgradeClientTls`) added for N9.4.**
//! The N9.2 header below originally said "N9.2 has no client-TLS surface —
//! that is Std.Http's job, N9.4/#6105"; this is that job. It lives HERE,
//! not in `_kernel_native/http_host.l`, for the same reason
//! `hostAcceptTls`/`hostUpgradeServerTls` live here rather than in a
//! caller's package: constructing a `Conn` requires touching its
//! package-private `fd`/`tlsConnHandle`/`alpn` fields (module header below),
//! so the function that builds one from a client-side handshake must be a
//! member of this package, exactly like its server-side counterpart.
//! `Std.HttpHost`'s native kernel calls `hostConnectTls` and otherwise reads
//! the resulting `Conn` only through `hostRead`/`hostWrite`/`hostClose`,
//! same as every other `Std.TcpHost` consumer.
//!
//! **Bounded operations (#9090).** `hostConnectBounded`,
//! `hostUpgradeClientTlsBounded`, `hostReadBounded` and `hostWriteBounded`
//! (with `WakePipe` and `BoundedError`) give an operation an absolute
//! deadline and a wake-up another thread can send, and say which of them
//! ended it. They exist for `Std.HttpHost`'s request limits and have no
//! dotnet counterpart yet; see the section of that name at the end of this
//! file.
//!
//! ## Representation: why `Listener`/`Conn` are plain records, not `opaque type`
//!
//! The issue text (and docs/61 §7 item 4) call for "an opaque type whose
//! destructor calls the matching free" — the natural ARC-idiomatic shape.
//! At the time this file was written, TWO things about the self-hosted
//! native backend ruled that out, verified by reading the code (not
//! assumed) before writing this file. **Gap 1 is now fixed** (#6234 part 1,
//! shipped after this file was written) — see the correction below; gap 2
//! remains open and is the only reason this file still uses plain records:
//!
//! 1. **FIXED, #6234 part 1.** At the time this file was written,
//!    `Llvm.Codegen`'s item-kind dispatch (`lyric-compiler/lyric/
//!    llvm_codegen.l`, the collection loop over `SourceFile.items`) had
//!    cases for `IRecord`/`IUnion`/`IEnum`/`IDistinctType`/`IInterface`/
//!    `IImpl`/`IProtected`/`ITypeAlias`/`IExternType` — no `IOpaque` case
//!    at all, so it fell to the wildcard arm and PANICKED at compile time:
//!    "this item form is not yet supported for --target native". Using
//!    `opaque type` here would not have compiled on native then.
//!    `Llvm.Codegen.opaqueToRecordDecl` now reshapes an `OpaqueTypeDecl`
//!    into the equivalent `RecordDecl` at item-collection time (both the
//!    single-file and bundled-stdlib paths), so `opaque type` compiles,
//!    constructs, and releases correctly on native — verified end to end
//!    against `Std.Tls`'s real `Certificate`/`Identity` opaque types
//!    (`llvm_tls_self_test.l` item B). `opaque type` is a perfectly usable
//!    shape for `Listener`/`Conn` today, as far as gap 1 alone goes.
//! 2. Even setting that aside, no Lyric-level mechanism exists yet for a
//!    heap type's destructor to run CUSTOM cleanup code (the free() call)
//!    on a raw resource: `04-arc-design.md`'s synthesised record/union
//!    destructor only releases reference-typed FIELDS (`recHasRefFields`/
//!    `isRefNType` in `llvm_codegen.l`, which only recognises `NPtr(NStruct
//!    (...))` — an ARC-managed heap pointer — as needing release; a raw
//!    `NativePtr[T]` field is inert data to it, exactly like an `Int`).
//!    There is no `@finalize`/custom-destructor annotation a user type can
//!    carry. **This gap (#6234 part 2) is still open and is now the SOLE
//!    reason this file doesn't use `opaque type`**: converting
//!    `Listener`/`Conn` to `opaque type` today would compile and run fine,
//!    but ARC release still wouldn't call `hostClose`/`hostStopListener`'s
//!    underlying free automatically — the explicit-call discipline below
//!    would still be required in practice, so there's no correctness or
//!    ergonomics win in switching representations until part 2 lands.
//!
//! Given gap 2 (gap 1 resolved, see above), this file follows the SAME
//! explicit-lifetime discipline every other `_kernel_native/` file already
//! uses for a long-lived resource (`_kernel_native/process_capture_host.l`'s
//! `rtProcessFree`/`_kernel_native/file_host.l`'s `freeC` — nothing here
//! is a new pattern): `Listener`/`Conn` are plain (non-opaque) `pub
//! record`s with package-PRIVATE fields (no `pub` on the fields
//! themselves — the same "public type, private fields, public accessor
//! functions" shape `_kernel_native/process_capture_host.l`'s
//! `ProcessCaptureResult` already uses), and `hostStopListener`/
//! `hostClose` are the explicit, always-must-be-called free path — the
//! exact API contract the dotnet `Std.TcpHost` twin already documents
//! (`Dispose`/`Close` are called explicitly there too; there is no GC
//! finalizer path on that managed target either). `Std.TcpHost` has no
//! JVM twin at all — only the dotnet one, at `_kernel/tcp_host.l` — unlike
//! `Std.TlsHost`/`Std.EncodingHost` below, which genuinely do have JVM
//! twins this file's own header comments compare against. No consumer of
//! this package can read `Listener.fd`/`Conn.tlsConnHandle` directly (no
//! `pub` field), so the encapsulation guarantee `opaque type` would have
//! given is preserved by ordinary visibility, just not by a
//! compiler-enforced ARC destructor.
//!
//! ## Representation: `Conn`'s TLS handle is a `Long`, not a `NativePtr[Byte]`
//!
//! `Conn` must survive across MULTIPLE separate top-level calls
//! (`hostAcceptTls` constructs it, `hostRead`/`hostWrite`/`hostClose` use
//! it later) — so its fields, unlike a `NativePtr[Byte]` local threaded
//! through a single function body (the `_kernel_native/
//! process_capture_host.l` async-op pattern), MUST be storable in a heap
//! record. The mode checker's N0100 boundary (`lyric-compiler/lyric/
//! mode_checker/modechecker_check.l`) documents record/union fields typed
//! `NativePtr[T]` as rejected "unconditionally (heap storage outlives any
//! frame)" — a real invariant about raw-pointer lifetime safety, not
//! merely an enforcement detail (its `checkNativeFfiBoundary` entry point
//! is not yet wired into the native bridge's pipeline, but the documented
//! invariant is honoured here regardless of whether today's compiler
//! would catch a violation).
//!
//! The fix is the same "opaque handle as integer" trick JNI's `jlong`
//! uses for a native peer pointer stashed in a Java field: every
//! `lyric_tls_*` handle in this file (`void*` in C) is declared on the
//! Lyric side as `Long` at BOTH its extern-func return position (server
//! ctx / conn construction) and its extern-func parameter position (every
//! later call taking that handle back) — never `NativePtr[Byte]`. A
//! pointer and an `i64` are the identical machine word on every triple
//! `--target native` supports today (x86-64 / AArch64, both LP64), so the
//! declared LLVM IR type at the `declare`/`call` site (`i64`, from
//! `Long`'s `NI64` mapping) carries the exact same calling-convention
//! register the real `void*`-typed C parameter/return expects — precisely
//! the "the extern declaration is the audited/trusted boundary" contract
//! every `_kernel_native/`/`_kernel/`/`_kernel_jvm/` file already relies
//! on for its `@axiom`-declared signatures. `0i64` is the sentinel for
//! "no TLS" (a plain connection): `malloc` never returns a NULL/0
//! pointer on success, so 0 can never collide with a real handle.
//!
//! A plain socket's fd, by contrast, genuinely IS an `Int` at the C ABI
//! (`int32_t`), so `Listener.fd`/`Conn.fd` need no such trick.
@axiom("lyric_sock_*/lyric_tls_* (lyric-rt/src/lyric_tls.c) conform to their documented contracts")
@io
package Std.TcpHost

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Tls as Tls
import Std.TlsHost as TlsHost
import Std.IoWait as IoWait
import Std.Time as Time

// =====================================================================
// Public error + connection types.
// =====================================================================
/// Every way a transport operation can fail — the exact case set the
/// dotnet `Std.TcpHost` twin exposes (there is no JVM twin of
/// `Std.TcpHost`), so a driver written against this type is portable to
/// whichever target(s) `Std.TcpHost` ships on.
/// How a `hostAccept`/`hostAcceptTls` failure should be treated by a
/// caller's own accept loop (issue #6805; `Std.HttpServer`'s native twin is
/// the first real consumer). Before this existed, `AcceptFailed` carried no
/// detail at all, so every accept() failure -- transient or not -- looked
/// identical to the caller and had to be treated as fatal.
@experimental
pub union AcceptFailureKind {
  // The listening socket itself is gone: the intentional
  // `hostStopListener` wake-pipe interrupt (see that function's own doc
  // comment, issue #6806), or a genuine unexpected socket-level fault. The
  // caller's accept loop should end.
  case AcceptFatal
  // An already-pending network error on the NEW connection, not the
  // listening socket -- `ECONNABORTED` and the handful of related codes
  // Linux's accept(2) documents passing through this way (a portability
  // wrinkle other BSD-derived accept() implementations don't share).
  // POSIX's own recommendation is to just retry immediately, exactly like
  // any other single bad peer being skipped elsewhere in this file.
  case AcceptTransient
  // `EMFILE`/`ENFILE`: the process- or system-wide open-file table is
  // full. Also not the listening socket's fault, but retrying immediately
  // would spin-loop burning CPU while every accept() call fails the same
  // way until something else closes a descriptor -- the caller should
  // back off briefly before retrying.
  case AcceptOverloaded
}

@experimental
pub union TcpError {
  case BindFailed(message: String)
  // `errno` is the raw platform errno (diagnostic detail alongside
  // `message`'s already-`strerror`'d text); `kind` is the portable
  // classification a caller's accept loop should actually branch on (see
  // `AcceptFailureKind`'s own doc comment) -- issue #6805.
  case AcceptFailed(message: String, errno: Int, kind: AcceptFailureKind)
  case TlsHandshakeFailed(message: String)
  case TransportFailed(message: String)
  // A rejected server-TLS configuration detected before any socket work —
  // mutual TLS requested (`requireClientCert`) with no `clientCa` to pin
  // trust to (mirrors the dotnet twin's #6042 guard).
  case TlsConfigInvalid(message: String)
}

/// Human-readable message for a TcpError.
@pure
@experimental
pub func TcpError.message(e: in TcpError): String {
  match e {
    case BindFailed(m) -> "bind failed: " + m
    case AcceptFailed(m, _, _) -> "accept failed: " + m
    case TlsHandshakeFailed(m) -> "TLS handshake failed: " + m
    case TransportFailed(m) -> "I/O error: " + m
    case TlsConfigInvalid(m) -> "TLS configuration invalid: " + m
  }
}

/// A bound, listening TCP socket. See the module header for why this is
/// a plain record (not `opaque type`) with package-private fields.
/// `wakeReadFd`/`wakeWriteFd` back the portable accept()-interrupt seam
/// (issue #6806) -- see `hostStopListener`'s doc comment.
@experimental
pub record Listener {
  fd: Int
  wakeReadFd: Int
  wakeWriteFd: Int
}

/// One accepted connection. `tlsConnHandle` is `0i64` for a plain
/// connection, or the seam's `lyric_tls_conn*` (as a `Long`, module
/// header) for a TLS one. `alpn` is the negotiated ALPN protocol (`""`
/// for a plain connection, or a TLS connection where the peer offered
/// none).
@experimental
pub record Conn {
  fd: Int
  tlsConnHandle: Long
  alpn: String
}

// =====================================================================
// Extern seam bindings (lyric-rt/src/lyric_tls.c).
// =====================================================================
extern func toC(s: String): NativePtr[Byte] = "lyric_string_to_cstring"

extern func freeC(p: NativePtr[Byte]): Unit = "lyric_cstring_free"

extern func rtLastErrorString(): String = "lyric_tls_last_error_string"

// --- Plain sockets ----------------------------------------------------
extern func rtSockConnect(host: NativePtr[Byte], port: Int): Int = "lyric_sock_connect"

extern func rtSockListen(ip: NativePtr[Byte], port: Int, backlog: Int): Int = "lyric_sock_listen"

// Diagnostic detail + portable classification for the most recent
// rtSockAcceptInterruptible failure ON THIS THREAD (issue #6805) -- see
// AcceptFailureKind's own doc comment for what the classification means.
extern func rtSockAcceptErrno(): Int = "lyric_sock_accept_errno"

extern func rtSockAcceptErrorClass(): Int = "lyric_sock_accept_error_class"

// Portable accept()-interrupt seam (issue #6806) -- see hostStopListener's
// doc comment below for why this replaces a bare rtSockAccept in
// hostAccept.
extern func rtSockWakePipeNew(readFdOut: NativePtr[Int], writeFdOut: NativePtr[Int]): Int = "lyric_sock_wake_pipe_new"

extern func rtSockWakePipeSignal(writeFd: Int): Int = "lyric_sock_wake_pipe_signal"

extern func rtSockAcceptInterruptible(listenFd: Int, wakeReadFd: Int): Int = "lyric_sock_accept_interruptible"

extern func rtSockLocalPort(fd: Int): Int = "lyric_sock_local_port"

extern func rtSockClose(fd: Int): Int = "lyric_sock_close"

extern func rtSockListenerRefuse(fd: Int): Int = "lyric_sock_listener_refuse"

extern func rtSockPeerString(fd: Int): String = "lyric_sock_peer_string"

// POSIX shutdown(2): interrupts a blocking read/write on `fd` from ANOTHER
// thread without invalidating the descriptor itself (unlike close(2), which
// would race a concurrent owner-thread close on the same fd if a stale
// reference to it survived — the classic fd-reuse hazard). `how = 2` is
// `SHUT_RDWR`'s numeric value, which is the same constant on every POSIX
// platform this project targets (Linux/macOS), so no platform table is
// needed the way `_kernel_native/libc.l`'s `oRdonly`/`oCreat`/etc. need one
// for open(2) flags. Used ONLY by `hostShutdown` below, for an already-
// ACCEPTED connection's fd -- `shutdown()` reliably interrupts a blocked
// read/write on a CONNECTED socket on every POSIX platform this project
// targets (unlike its behaviour on a LISTENING socket, which is Linux-only
// and is why `hostStopListener` below uses the wake-pipe seam instead;
// issue #6806). Bound through lyric-rt so a target without BSD sockets
// (wasm32-wasi) still links.
extern func rtShutdown(fd: Int, how: Int): Int = "lyric_sock_shutdown"

extern func rtSockReadBytes(fd: Int, maxBytes: Long, okOut: NativePtr[Int]): slice[Byte] = "lyric_sock_read_bytes"

extern func rtSockWriteBytes(fd: Int, bytes: slice[Byte]): Long = "lyric_sock_write_bytes"

// The non-blocking forms behind the asynchronous twins (#8494).
extern func rtSockTryAccept(listenFd: Int): Int = "lyric_sock_try_accept"

extern func rtSockTryReadBytes(fd: Int, maxBytes: Long, statusOut: NativePtr[Int]): slice[Byte] = "lyric_sock_try_read_bytes"

extern func rtSockTryWriteBytes(fd: Int, bytes: slice[Byte], offset: Long): Long = "lyric_sock_try_write_bytes"

extern func rtSockIoTimeoutMs(fd: Int): Int = "lyric_sock_io_timeout_ms"

// A bare `NativePtr[T]` record field is rejected by the N0100 mode checker, so
// long-lived handles are stored as `Long`; the externs below take the pointer
// the C side declares (32-bit on wasm32), converted at the call boundary.
extern func rtPtrToLong(p: NativePtr[Byte]): Long = "lyric_ptr_to_long"

extern func rtLongToPtr(v: Long): NativePtr[Byte] = "lyric_long_to_ptr"

// --- TLS (server-side) --------------------------------------------------
extern func rtTlsServerNewRaw(certPem: NativePtr[Byte], keyPem: NativePtr[Byte], minVersion: Int, clientCaPem: NativePtr[Byte], requireClientCert: Int, alpnCsv: NativePtr[Byte]): NativePtr[Byte] = "lyric_tls_server_new"

func rtTlsServerNew(
  certPem: NativePtr[Byte],
  keyPem: NativePtr[Byte],
  minVersion: Int,
  clientCaPem: NativePtr[Byte],
  requireClientCert: Int,
  alpnCsv: NativePtr[Byte],
): Long {
  rtPtrToLong(rtTlsServerNewRaw(certPem, keyPem, minVersion, clientCaPem, requireClientCert, alpnCsv))
}

extern func rtTlsServerAcceptRaw(serverCtx: NativePtr[Byte], fd: Int): NativePtr[Byte] = "lyric_tls_server_accept"

func rtTlsServerAccept(serverCtx: Long, fd: Int): Long {
  rtPtrToLong(rtTlsServerAcceptRaw(rtLongToPtr(serverCtx), fd))
}

extern func rtSockSetTimeouts(fd: Int, timeoutMs: Int): Int = "lyric_sock_set_timeouts"

extern func rtTlsCtxFreeRaw(ctx: NativePtr[Byte]): Unit = "lyric_tls_ctx_free"

func rtTlsCtxFree(ctx: Long): Unit {
  rtTlsCtxFreeRaw(rtLongToPtr(ctx))
}

extern func rtTlsShutdownRaw(conn: NativePtr[Byte]): Unit = "lyric_tls_shutdown"

func rtTlsShutdown(conn: Long): Unit {
  rtTlsShutdownRaw(rtLongToPtr(conn))
}

extern func rtTlsFreeRaw(conn: NativePtr[Byte]): Unit = "lyric_tls_free"

func rtTlsFree(conn: Long): Unit {
  rtTlsFreeRaw(rtLongToPtr(conn))
}

extern func rtTlsAlpnStringRaw(conn: NativePtr[Byte]): String = "lyric_tls_alpn_string"

func rtTlsAlpnString(conn: Long): String {
  rtTlsAlpnStringRaw(rtLongToPtr(conn))
}

extern func rtTlsReadBytesRaw(conn: NativePtr[Byte], maxBytes: Long, okOut: NativePtr[Int]): slice[Byte] = "lyric_tls_read_bytes"

func rtTlsReadBytes(conn: Long, maxBytes: Long, okOut: NativePtr[Int]): slice[Byte] {
  rtTlsReadBytesRaw(rtLongToPtr(conn), maxBytes, okOut)
}

extern func rtTlsWriteBytesRaw(conn: NativePtr[Byte], bytes: slice[Byte]): Long = "lyric_tls_write_bytes"

func rtTlsWriteBytes(conn: Long, bytes: slice[Byte]): Long {
  rtTlsWriteBytesRaw(rtLongToPtr(conn), bytes)
}

// --- TLS (client-side; N9.4, issue #6105) -------------------------------
extern func rtTlsClientNewRaw(caPem: NativePtr[Byte], minVersion: Int, insecure: Int): NativePtr[Byte] = "lyric_tls_client_new"

func rtTlsClientNew(caPem: NativePtr[Byte], minVersion: Int, insecure: Int): Long {
  rtPtrToLong(rtTlsClientNewRaw(caPem, minVersion, insecure))
}

extern func rtTlsClientNewAdditiveRaw(caPem: NativePtr[Byte], minVersion: Int, insecure: Int): NativePtr[Byte] = "lyric_tls_client_new_additive"

func rtTlsClientNewAdditive(caPem: NativePtr[Byte], minVersion: Int, insecure: Int): Long {
  rtPtrToLong(rtTlsClientNewAdditiveRaw(caPem, minVersion, insecure))
}

extern func rtTlsClientSetIdentityRaw(clientCtx: NativePtr[Byte], certPem: NativePtr[Byte], keyPem: NativePtr[Byte]): Int = "lyric_tls_client_set_identity"

func rtTlsClientSetIdentity(clientCtx: Long, certPem: NativePtr[Byte], keyPem: NativePtr[Byte]): Int {
  rtTlsClientSetIdentityRaw(rtLongToPtr(clientCtx), certPem, keyPem)
}

extern func rtTlsClientConnectRaw(clientCtx: NativePtr[Byte], fd: Int, sniHost: NativePtr[Byte], alpnCsv: NativePtr[Byte]): NativePtr[Byte] = "lyric_tls_client_connect"

func rtTlsClientConnect(clientCtx: Long, fd: Int, sniHost: NativePtr[Byte], alpnCsv: NativePtr[Byte]): Long {
  rtPtrToLong(rtTlsClientConnectRaw(rtLongToPtr(clientCtx), fd, sniHost, alpnCsv))
}

// The bounded forms (lyric_rt.h, "Bounded operations"): each takes an absolute
// `lyric_monotonic_nanos` deadline (0 = none) and a wake pipe's read end
// (-1 = none) and reports a status: 1 done, 0 failed, 2 the deadline passed,
// 3 the wake pipe was signalled.
extern func rtSockConnectBounded(host: NativePtr[Byte], port: Int, deadlineNanos: Long, wakeFd: Int): Int = "lyric_sock_connect_bounded"

extern func rtSockReadBytesBounded(fd: Int, maxBytes: Long, deadlineNanos: Long, wakeFd: Int, statusOut: NativePtr[Int]): slice[Byte] = "lyric_sock_read_bytes_bounded"

extern func rtSockWriteBytesBounded(fd: Int, bytes: slice[Byte], deadlineNanos: Long, wakeFd: Int): Int = "lyric_sock_write_bytes_bounded"

extern func rtTlsClientConnectBoundedRaw(clientCtx: NativePtr[Byte], fd: Int, sniHost: NativePtr[Byte], alpnCsv: NativePtr[Byte], deadlineNanos: Long, wakeFd: Int, statusOut: NativePtr[Int]): NativePtr[Byte] = "lyric_tls_client_connect_bounded"

extern func rtTlsReadBytesBoundedRaw(conn: NativePtr[Byte], fd: Int, maxBytes: Long, deadlineNanos: Long, wakeFd: Int, statusOut: NativePtr[Int]): slice[Byte] = "lyric_tls_read_bytes_bounded"

extern func rtTlsWriteBytesBoundedRaw(conn: NativePtr[Byte], fd: Int, bytes: slice[Byte], deadlineNanos: Long, wakeFd: Int): Int = "lyric_tls_write_bytes_bounded"

// The listen queue length `hostListen` asks for; the operating system clamps it
// to its own limit (`somaxconn`), as on dotnet and the JVM.
val defaultListenBacklog: Int = 4096

val boundedDone: Int = 1

val boundedDeadline: Int = 2

val boundedInterrupted: Int = 3

// The server's ALPN preference list — `h2` first, matching docs/61 §6.4
// phase 4.4 and the dotnet twin's `setApplicationProtocols`; a peer that
// offers only `http/1.1` (or no ALPN) falls back to HTTP/1.1.
@cfg(not(target_os = "windows"))
val alpnPreference: String = "h2,http/1.1"

// Schannel's connection state is not safe for the concurrent read and write an
// HTTP/2 server does on one connection (its reader task against its connection
// task), and the Windows transport has no per-connection lock yet, so a Windows
// server offers HTTP/1.1 only.
@cfg(target_os = "windows")
val alpnPreference: String = "http/1.1"

// =====================================================================
// Public API.
// =====================================================================
/// Bind a listening TCP socket to `host`:`port`. `host` is an IP literal
/// (e.g. `"127.0.0.1"` / `"0.0.0.0"` / `"::"`), not a DNS name — the
/// transport does not resolve names (matches the dotnet twin). A bind
/// failure (port in use, permission denied, malformed address) is
/// `Err(BindFailed(...))`. Also allocates the wake pipe `hostAccept`/
/// `hostStopListener` use to implement a portable accept() interrupt
/// (issue #6806); a failure to allocate it closes the just-bound socket
/// and reports `BindFailed` too, since a `Listener` this kernel cannot
/// later interrupt is not safely usable.
@experimental
pub func hostListen(host: in String, port: in Int): Result[Listener, TcpError] {
  hostListenWithBacklog(host, port, defaultListenBacklog)
}

/// As `hostListen`, with an explicit listen queue length. The operating system
/// clamps `backlog` to its own limit; a value below 1 asks for the default.
@unsafe_ffi
@experimental
pub func hostListenWithBacklog(host: in String, port: in Int, backlog: in Int): Result[Listener, TcpError] {
  val c = toC(host)
  val queue = if backlog < 1 { defaultListenBacklog } else { backlog }
  val fd = rtSockListen(c, port, queue)
  freeC(c)
  if fd >= 0 {
    var wakeRead: Int = -1
    var wakeWrite: Int = -1
    val pipeRc = rtSockWakePipeNew(nativeAddrOf(wakeRead), nativeAddrOf(wakeWrite))
    if pipeRc == 0 {
      Ok(value = Listener(fd = fd, wakeReadFd = wakeRead, wakeWriteFd = wakeWrite))
    } else {
      val msg = rtLastErrorString()
      val _ = rtSockClose(fd)
      Err(error = BindFailed(message = msg))
    }
  } else {
    Err(error = BindFailed(message = rtLastErrorString()))
  }
}

/// Dial a plain (non-TLS) TCP connection to `host`:`port`. `host` may be
/// an IP literal or a DNS name (`lyric_sock_connect`'s `getaddrinfo`
/// resolves it). `connectTimeoutMs` bounds the connect, name resolution
/// included (`0` = the operating system's own limit). A connect failure
/// (refused, unreachable, unresolved, timed out) is
/// `Err(TransportFailed(...))`.
@unsafe_ffi
@experimental
pub func hostConnect(host: in String, port: in Int, connectTimeoutMs: in Int): Result[Conn, TcpError]
  requires: connectTimeoutMs >= 0
{
  if connectTimeoutMs > 0 {
    return hostConnectLimited(host, port, connectTimeoutMs)
  }
  val c = toC(host)
  val fd = rtSockConnect(c, port)
  freeC(c)
  if fd >= 0 {
    Ok(value = Conn(fd = fd, tlsConnHandle = 0i64, alpn = ""))
  } else {
    Err(error = TransportFailed(message = rtLastErrorString()))
  }
}

/// Interrupt a blocked `hostAccept`/`hostAcceptTls` call on this
/// `Listener`'s accept-loop thread. Idempotent-safe: signaling more than
/// once is harmless (`rtSockWakePipeSignal`'s own doc comment).
///
/// **It also stops the listening socket accepting (#9184).** A connect made
/// after this returns is refused, as on the dotnet and JVM twins, whose stop
/// closes the socket: `rtSockListenerRefuse` takes the socket out of the
/// kernel's listening state and leaves the descriptor NUMBER allocated, so the
/// fd-reuse hazard below cannot arise. On Windows (no `dup2` equivalent) the
/// socket keeps listening until `hostCloseListener`.
///
/// **Does NOT close the descriptor — see `hostCloseListener` below for that,
/// and read this doc comment in full before calling either.** An earlier
/// version of this function signaled AND closed the listening socket and
/// the wake pipe all in one call, immediately, on the calling (stopping)
/// thread. Review found a real TOCTOU fd-reuse race in that (issue
/// #6883): the accept-loop thread's `poll()` waking up on the pipe
/// becoming readable does not mean that thread has yet run its own
/// drain `read()` — closing the pipe fds (or the listening socket) from
/// this thread in the meantime can let an UNRELATED fd open elsewhere in
/// the process reuse the just-freed fd number before the stale accept
/// thread's read/next-`poll()` call runs, corrupting or stealing bytes
/// from that unrelated resource instead of harmlessly no-op'ing.
///
/// **Portable accept()-interrupt via a self-pipe (issue #6806), not
/// `shutdown()` on the listening socket.** An earlier version of this
/// function called `rtShutdown(l.fd, 2)` before `rtSockClose` to unblock a
/// concurrent, already-blocked `hostAccept` on the accept-loop thread —
/// Linux documents `shutdown()` on a LISTENING socket delivering an error
/// (`EINVAL`) to a blocked `accept()` on the same fd, which worked, but
/// ONLY on Linux: on macOS/BSD, `shutdown()` on a listening socket returns
/// `ENOTCONN` and does not unblock a concurrently-blocked `accept()` at
/// all, so `Std.HttpServer.stopListener`'s `pthreadJoin` on that thread
/// hung forever there. `hostAccept` below no longer calls the bare
/// blocking `rtSockAccept` seam at all — it calls
/// `rtSockAcceptInterruptible`, which `poll(2)`s the listening socket
/// alongside the read end of a private pipe (`Listener.wakeReadFd`,
/// allocated in `hostListen`) and returns a `-2` sentinel the instant
/// EITHER a connection arrives OR that pipe becomes readable, without ever
/// calling `accept()` on the interrupt path. This function writes a
/// single byte to `wakeWriteFd` (`rtSockWakePipeSignal`) to trigger that
/// wakeup — an ordinary pipe write, portable to every POSIX target this
/// project builds for, not a Linux-specific socket-state side effect.
///
/// **Required calling convention (issue #6883):** a caller MUST join (or
/// otherwise positively confirm the exit of) the accept-loop thread
/// BEFORE calling `hostCloseListener` — never call it immediately after
/// this function the way an earlier version of this file did internally.
/// `Std.HttpServer.stopListener` is the reference caller: it calls this
/// function, `pthreadJoin`s `acceptTid`, and only THEN calls
/// `hostCloseListener`.
///
/// **Note for callers on other threads:** this only wakes an
/// `rtSockAcceptInterruptible` call that reads THIS `Listener`'s
/// `wakeReadFd` — i.e. `hostAccept`/`hostAcceptTls` on the SAME `Listener`
/// value. It does not touch any already-accepted `Conn` (use
/// `hostShutdown` for that, per that function's own doc comment).
@experimental
pub func hostStopListener(l: in Listener): Unit {
  val _ = rtSockWakePipeSignal(l.wakeWriteFd)
  // The listening socket stops accepting now (#9184): a connect after this
  // call is refused. The descriptor number stays allocated until
  // `hostCloseListener`, so an accept thread still on its way into
  // `poll`/`accept` can only fail on it, never reach a descriptor another
  // thread opened in the meantime (#6883).
  val _2 = rtSockListenerRefuse(l.fd)
}

/// Release a `Listener`'s OS resources (the listening socket and the wake
/// pipe). Idempotent-safe: a redundant close is swallowed rather than
/// surfaced (matches the dotnet twin's `Dispose`/`Close` contract).
///
/// **Call this only after the accept-loop thread has already exited** —
/// see `hostStopListener`'s own doc comment (issue #6883) for why closing
/// these fds while that thread might still be mid-wakeup is a TOCTOU
/// fd-reuse hazard. A `Listener` whose accept-loop thread was NEVER
/// spawned in the first place (e.g. a `pthreadCreate` failure during
/// `startListener`/`startListenerTls`) has no such thread to wait for, so
/// this may be called directly there with no preceding `hostStopListener`
/// call at all — signaling an unused wake pipe would be harmless but
/// serves no purpose either.
@experimental
pub func hostCloseListener(l: in Listener): Unit {
  val _ = rtSockClose(l.fd)
  val _ = rtSockClose(l.wakeReadFd)
  val _ = rtSockClose(l.wakeWriteFd)
}

/// The port `l` is actually bound to (`getsockname` under the hood) —
/// lets a caller bind an ephemeral port (`hostListen(host, 0)`) and read
/// back the kernel-assigned one, the same pattern `lyric_tls_test.c`'s
/// own `lyric_sock_local_port` already uses to avoid fixed-port CI
/// flakiness. Native-only: the dotnet `Std.TcpHost` twin has no
/// equivalent accessor (no consumer needs one there yet), so this is not
/// a cross-target parity claim, just a native testing/operational
/// convenience over a seam function that already existed for N9.1.
@experimental
pub func hostLocalPort(l: in Listener): Int {
  rtSockLocalPort(l.fd)
}

// Maps rtSockAcceptErrorClass's portable classification code to the typed
// AcceptFailureKind a caller's accept loop actually branches on (issue
// #6805). See lyric_sock_accept_error_class's own doc comment in
// lyric_rt.h for what each code means.
func acceptFailureKindFromClass(classCode: in Int): AcceptFailureKind {
  if classCode == 1 {
    AcceptTransient
  } else if classCode == 2 {
    AcceptOverloaded
  } else {
    AcceptFatal
  }
}

/// Block until a client connects, returning a plain (non-TLS) connection,
/// OR until `hostStopListener` is called on this same `Listener` from
/// another thread (issue #6806). `alpn` is always `""` for a plain
/// connection. A failure carries a classified `AcceptFailureKind` (issue
/// #6805) so a caller's own accept loop can retry a transient or
/// resource-exhaustion failure instead of treating every accept() error as
/// fatal to the whole listener; an interrupt from `hostStopListener`
/// always classifies as `AcceptFatal` (the caller's accept loop should
/// end), same as the fatal case ever was.
///
/// Uses `rtSockAcceptInterruptible`, NOT the bare blocking `rtSockAccept`
/// — see `hostStopListener`'s doc comment for why (issue #6806: the prior
/// `rtSockAccept`-based design relied on a Linux-only `shutdown()` side
/// effect to unblock this call, which macOS/BSD do not share).
@experimental
pub func hostAccept(l: in Listener): Result[Conn, TcpError] {
  val fd = rtSockAcceptInterruptible(l.fd, l.wakeReadFd)
  if fd >= 0 {
    Ok(value = Conn(fd = fd, tlsConnHandle = 0i64, alpn = ""))
  } else if fd == -2 {
    // The portable interrupt sentinel (hostStopListener was called on this
    // Listener from another thread) -- always AcceptFatal, matching the
    // classification a caller's accept loop already treats as "end the
    // loop" (acceptFailureKindFromClass's own default arm, below).
    Err(error = AcceptFailed(message = rtLastErrorString(), errno = 0, kind = AcceptFatal))
  } else {
    val rawErrno = rtSockAcceptErrno()
    val kind = acceptFailureKindFromClass(rtSockAcceptErrorClass())
    Err(error = AcceptFailed(message = rtLastErrorString(), errno = rawErrno, kind = kind))
  }
}

// mTLS misconfiguration guard (mirrors the dotnet twin's #6042 check):
// `requireClientCert` with no `clientCa` would mean no client-certificate
// verification actually happens at the seam (lyric_tls_server_new treats
// an empty client_ca_pem as "no CA to verify against" regardless of
// require_client_cert — see lyric_tls_test.c's
// test_server_require_client_cert_without_ca, which locks in that exact
// seam behaviour), silently defeating the purpose of private-CA mutual
// TLS. Rejected loudly here before any socket work, not silently
// downgraded.
func validateServerConfig(cfg: in Tls.TlsServerConfig): Option[TcpError] {
  if cfg.requireClientCert {
    match cfg.clientCa {
      case None -> Some(
        value = TlsConfigInvalid(
          message = "requireClientCert is set but no clientCa is configured; mutual TLS must pin trust to a client CA " +
            "(refusing to fall back to the system trust store, which would accept any publicly-trusted client certificate)"
        )
      )
      case Some(_) -> None
    }
  } else {
    None
  }
}

func tlsVersionNumber(v: in Tls.TlsVersion): Int {
  match v {
    case Tls13 -> 13
    case Tls12 -> 12
  }
}

// Build a server TLS context from `cfg` (identity, minimum version, mTLS,
// ALPN preference). It is owned by the `ServerTls` that
// `hostPrepareServerTls` wraps it in, shared read-only by every handshake
// upgraded with it, and freed by `hostReleaseServerTls`.
@unsafe_ffi
func buildServerCtx(cfg: in Tls.TlsServerConfig): Result[Long, TcpError] {
  // Explicit static-call form (`Tls.Identity.rawHandle(cfg.identity)`), NOT the
  // UFCS spelling (`cfg.identity.rawHandle()`): the native backend's
  // bundled-import-closure UFCS resolver does not find an `internal`
  // cross-package function by receiver-method lookup (confirmed by direct
  // repro: "method '.rawHandle' on this receiver is not yet supported for
  // --target native (no matching function 'rawHandle/1' in the bundled
  // import closure)"), while the plain call form resolves and lowers
  // correctly. N9.4/#6105 (this file's own client identity handling below
  // hit the identical gap first — fixed here too since `hostAcceptTls`'s
  // real accept path was never previously exercised on native, item D of
  // `llvm_tls_self_test.l`'s own header).
  val handle: TlsHost.CertHandle = Tls.Identity.rawHandle(cfg.identity)
  val keyPem = match handle.keyPem {
    case Some(k) -> k
    // Std.Tls only ever constructs an Identity's handle via
    // hostIdentityFromPemBytes, which always populates keyPem — a
    // certificate-only handle can never reach here through Identity's
    // type (invariant violation, not a user-reachable error).
    case None -> panic("Std.TcpHost: TlsServerConfig.identity has no private key (invariant violation)")
  }
  val clientCaPem = match cfg.clientCa {
    case Some(ca) -> TlsHost.hostCertsPem(Tls.Certificate.rawHandles(ca))
    case None -> ""
  }
  val requireClientCert = if cfg.requireClientCert { 1 } else { 0 }
  val certC = toC(handle.certPem)
  val keyC = toC(keyPem)
  val caC = toC(clientCaPem)
  val alpnC = toC(alpnPreference)
  val ctx = rtTlsServerNew(certC, keyC, tlsVersionNumber(cfg.minVersion), caC, requireClientCert, alpnC)
  freeC(alpnC)
  freeC(caC)
  freeC(keyC)
  freeC(certC)
  if ctx != 0i64 {
    Ok(value = ctx)
  } else {
    Err(error = TlsConfigInvalid(message = rtLastErrorString()))
  }
}

/// Block until a client connects, then terminate TLS on the connection as
/// a server using `cfg` (server certificate, minimum version, ALPN, and
/// mTLS). A handshake failure — including an mTLS client that presents no
/// certificate or one that does not chain to `cfg.clientCa` — is
/// `Err(TlsHandshakeFailed(...))`, and the underlying socket is closed
/// before returning so a rejected peer never leaks a connection.
@experimental
pub func hostAcceptTls(l: in Listener, cfg: in Tls.TlsServerConfig): Result[Conn, TcpError] {
  // A mutual-TLS misconfiguration (`requireClientCert` with no `clientCa`,
  // #6042) is refused before any accept, as on dotnet and the JVM: waiting for
  // a peer first would block the caller indefinitely on a configuration that
  // can never serve one. `hostUpgradeServerTls` validates again, which is
  // cheap against an accept.
  match validateServerConfig(cfg) {
    case Some(e) -> return Err(error = e)
    case None -> ()
  }
  match hostAccept(l) {
    case Err(e) -> Err(error = e)
    case Ok(plain) -> hostUpgradeServerTls(plain, cfg)
  }
}

/// A server TLS configuration validated and compiled once, for reuse across
/// every connection a listener accepts (#7268). `ctx` is the seam's server
/// `SSL_CTX` wrapper (as a `Long`, module header); OpenSSL allows concurrent
/// `SSL_new` calls against one context, so handshakes on different threads
/// share it. The owner must call `hostReleaseServerTls` exactly once after
/// the last upgrade that uses it has returned.
@experimental
pub record ServerTls {
  ctx: Long
}

/// Validate `cfg` and build its reusable server TLS context. A mutual-TLS
/// misconfiguration (`requireClientCert` with no `clientCa`, #6042) or an
/// identity OpenSSL rejects is `Err(TlsConfigInvalid(...))`.
@experimental
pub func hostPrepareServerTls(cfg: in Tls.TlsServerConfig): Result[ServerTls, TcpError] {
  match validateServerConfig(cfg) {
    case Some(e) -> Err(error = e)
    case None -> match buildServerCtx(cfg) {
      case Ok(ctx) -> Ok(value = ServerTls(ctx = ctx))
      case Err(e) -> Err(error = e)
    }
  }
}

/// Free the TLS context a `ServerTls` owns. Must run exactly once, after
/// every upgrade that uses it has returned.
@experimental
pub func hostReleaseServerTls(t: in ServerTls): Unit {
  rtTlsCtxFree(t.ctx)
}

/// Bound every subsequent blocking read and write on `conn` to `timeoutMs`
/// milliseconds of inactivity (`0` = no limit). A read or write that times
/// out returns `Err(TransportFailed(...))`. Best-effort: a socket that is
/// already closed ignores the call (its next read or write fails anyway).
@experimental
pub func hostSetIoTimeout(conn: in Conn, timeoutMs: in Int): Unit
  requires: timeoutMs >= 0
{
  val _ = rtSockSetTimeouts(conn.fd, timeoutMs)
}

/// Terminate TLS on an already-accepted plain connection (the accept/upgrade
/// split so a driver can run the handshake off its accept loop, #7268).
/// `handshakeTimeoutMs` (`0` = no limit) bounds each blocking socket operation
/// of the handshake, so a peer that connects and never finishes its
/// ClientHello fails instead of holding the connection open forever; the
/// timeout is cleared again on success. On `Err` the plain `conn` is left for
/// the caller to `hostClose`, so a caller that tracks live connections can
/// deregister it before its socket is released.
@experimental
pub func hostUpgradeServerTlsPrepared(
  conn: in Conn, tls: in ServerTls, handshakeTimeoutMs: in Int
): Result[Conn, TcpError]
  requires: handshakeTimeoutMs >= 0
{
  // An unarmed timeout would leave this handshake unbounded, the exact
  // hazard the parameter exists for, so failing to set it fails the upgrade.
  if handshakeTimeoutMs > 0 and rtSockSetTimeouts(conn.fd, handshakeTimeoutMs) != 0 {
    return Err(error = TransportFailed(message = rtLastErrorString()))
  }
  val tlsConn = rtTlsServerAccept(tls.ctx, conn.fd)
  if tlsConn == 0i64 {
    Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
  } else {
    if handshakeTimeoutMs > 0 {
      val _ = rtSockSetTimeouts(conn.fd, 0)
    }
    val alpn = rtTlsAlpnString(tlsConn)
    Ok(value = Conn(fd = conn.fd, tlsConnHandle = tlsConn, alpn = alpn))
  }
}

/// Terminate TLS on an already-accepted plain connection using `cfg`, with no
/// handshake timeout. On failure the socket is closed before returning, so a
/// rejected peer never leaks a connection. Builds (and frees) a TLS context
/// for this one
/// connection; a driver upgrading many connections should call
/// `hostPrepareServerTls` once and `hostUpgradeServerTlsPrepared` per
/// connection instead.
@experimental
pub func hostUpgradeServerTls(conn: in Conn, cfg: in Tls.TlsServerConfig): Result[Conn, TcpError] {
  match hostPrepareServerTls(cfg) {
    case Err(e) -> {
      val _ = rtSockClose(conn.fd)
      Err(error = e)
    }
    case Ok(tls) -> {
      val result = hostUpgradeServerTlsPrepared(conn, tls, 0)
      hostReleaseServerTls(tls)
      match result {
        case Ok(upgraded) -> Ok(value = upgraded)
        case Err(e) -> {
          val _ = rtSockClose(conn.fd)
          Err(error = e)
        }
      }
    }
  }
}

/// The negotiated ALPN protocol for this connection (`"http/1.1"`, `"h2"`,
/// or `""` when none was negotiated / the connection is plain). A driver
/// selects the engine's connection FSM on this value (docs/61 §6.4).
@experimental
pub func hostAlpn(c: in Conn): String {
  c.alpn
}

/// Read up to `maxBytes` bytes from the connection, blocking until at
/// least one byte arrives. Returns the bytes actually read; an empty
/// slice means the peer closed its half of the connection (EOF). A
/// socket/TLS error is `Err(TransportFailed(...))`.
@unsafe_ffi
@experimental
pub func hostRead(c: in Conn, maxBytes: in Int): Result[slice[Byte], TcpError]
  requires: maxBytes > 0
{
  var ok: Int = 0
  val bytes = if c.tlsConnHandle != 0i64 {
    rtTlsReadBytes(c.tlsConnHandle, maxBytes.toLong(), nativeAddrOf(ok))
  } else {
    rtSockReadBytes(c.fd, maxBytes.toLong(), nativeAddrOf(ok))
  }
  if ok == 1 {
    Ok(value = bytes)
  } else {
    Err(error = TransportFailed(message = rtLastErrorString()))
  }
}

/// Write all of `bytes` to the connection. A broken pipe / reset
/// connection is `Err(TransportFailed(...))` rather than an uncaught
/// panic.
@experimental
pub func hostWrite(c: in Conn, bytes: in slice[Byte]): Result[Unit, TcpError] {
  val n = if c.tlsConnHandle != 0i64 { rtTlsWriteBytes(c.tlsConnHandle, bytes) } else { rtSockWriteBytes(c.fd, bytes) }
  if n < 0i64 {
    Err(error = TransportFailed(message = rtLastErrorString()))
  } else {
    Ok(value = ())
  }
}

// ── Asynchronous twins (the async I/O reactor, #8494, D405) ─────────────────
// Inside an `async func`, the code generator lowers an awaited call of
// `hostAccept`, `hostRead` or `hostWrite` as a call of the twin below
// (`Lyric.LlvmCodegen.nativeAsyncTwin`).  Each tries the operation without
// blocking and, while the socket is not ready, parks only the calling task on
// the reactor (`Std.IoWait.waitFd`), so a scheduler thread is never held by a
// connection that has nothing to say.  Results and errors are the synchronous
// functions'.  A TLS connection keeps the synchronous path: a readable socket
// does not mean a whole TLS record is there (#8811).
/// `hostAccept` for a coroutine: waits on the listening socket and on the
/// listener's wake pipe, so `hostStopListener` still ends the accept loop.
@experimental
pub async func hostAcceptAsync(l: in Listener): Result[Conn, TcpError] {
  while true {
    val fd = rtSockTryAccept(l.fd)
    if fd >= 0 {
      return Ok(value = Conn(fd = fd, tlsConnHandle = 0i64, alpn = ""))
    }
    if fd != 0 - 2 {
      val rawErrno = rtSockAcceptErrno()
      val kind = acceptFailureKindFromClass(rtSockAcceptErrorClass())
      return Err(error = AcceptFailed(message = rtLastErrorString(), errno = rawErrno, kind = kind))
    }
    val ready = IoWait.waitFd2(l.fd, IoWait.ioRead, l.wakeReadFd, IoWait.ioRead, 0 - 1)
    if ready.shr(IoWait.ioSecondShift) != 0 {
      // hostStopListener signalled the wake pipe: the same AcceptFatal the
      // synchronous accept reports for its interrupt sentinel.
      return Err(error = AcceptFailed(message = "the listener was stopped", errno = 0, kind = AcceptFatal))
    }
  }
  Err(error = AcceptFailed(message = "the listener was stopped", errno = 0, kind = AcceptFatal))
}

/// `hostRead` for a coroutine.  The timeout `hostSetIoTimeout` gave the
/// connection bounds the wait, as it bounds the synchronous read.
@unsafe_ffi
@experimental
pub async func hostReadAsync(c: in Conn, maxBytes: in Int): Result[slice[Byte], TcpError]
  requires: maxBytes > 0
{
  if c.tlsConnHandle != 0i64 {
    return hostRead(c, maxBytes)
  }
  val timeoutMs = rtSockIoTimeoutMs(c.fd)
  while true {
    var status: Int = 0
    val bytes = rtSockTryReadBytes(c.fd, maxBytes.toLong(), nativeAddrOf(status))
    if status == 1 {
      return Ok(value = bytes)
    }
    if status == 0 {
      return Err(error = TransportFailed(message = rtLastErrorString()))
    }
    if IoWait.waitFd(c.fd, IoWait.ioRead, timeoutMs) == 0 {
      return Err(error = TransportFailed(message = "read: timed out"))
    }
  }
  Err(error = TransportFailed(message = "read: timed out"))
}

/// `hostWrite` for a coroutine: writes what the socket takes and waits for
/// room for the rest.
@experimental
pub async func hostWriteAsync(c: in Conn, bytes: in slice[Byte]): Result[Unit, TcpError] {
  if c.tlsConnHandle != 0i64 {
    return hostWrite(c, bytes)
  }
  val timeoutMs = rtSockIoTimeoutMs(c.fd)
  var offset: Long = 0i64
  val total = bytes.length.toLong()
  while offset < total {
    val n = rtSockTryWriteBytes(c.fd, bytes, offset)
    if n == 0i64 - 1i64 {
      return Err(error = TransportFailed(message = rtLastErrorString()))
    }
    if n == 0i64 - 2i64 {
      if IoWait.waitFd(c.fd, IoWait.ioWrite, timeoutMs) == 0 {
        return Err(error = TransportFailed(message = "write: timed out"))
      }
    } else {
      offset = offset + n
    }
  }
  Ok(value = ())
}

/// Close the connection, releasing the socket and (for a TLS connection)
/// the seam's connection handle. Swallows a double-close.
@experimental
pub func hostClose(c: in Conn): Unit {
  if c.tlsConnHandle != 0i64 {
    rtTlsShutdown(c.tlsConnHandle)
    rtTlsFree(c.tlsConnHandle)
  }
  val _ = rtSockClose(c.fd)
}

/// The peer's address as `"ip:port"` (`"[ip]:port"` for IPv6), or `""` if it
/// cannot be determined. Best effort, a diagnostic value that is never
/// load-bearing for protocol correctness (same contract as the dotnet twin).
@experimental
pub func hostRemoteAddress(c: in Conn): String {
  rtSockPeerString(c.fd)
}

/// The raw file descriptor backing this connection. Exposed for a caller
/// (e.g. `Std.HttpServer`'s native twin) that needs to identify a specific
/// live `Conn` in its own registry -- matching by fd -- without holding the
/// whole `Conn` value past the point its natural owner (the thread that
/// will eventually `hostClose` it) still needs it.
@experimental
pub func hostFd(c: in Conn): Int {
  c.fd
}

/// Interrupt a blocking `hostRead`/`hostWrite` in progress on this
/// connection FROM ANOTHER THREAD, without releasing the underlying
/// descriptor (that stays the owning thread's job, via `hostClose`). A raw
/// `shutdown(fd, SHUT_RDWR)`: works for both a plain and a TLS connection,
/// since it interrupts the underlying socket syscall a blocked
/// `recv()`/`SSL_read()` (etc.) is itself waiting on, regardless of any TLS
/// layered on top. The descriptor itself remains valid and must still be
/// `hostClose`'d by its owner -- this is a wake-up, not a close. Callers
/// coordinating a concurrent shutdown must ensure the fd has not ALREADY
/// been `hostClose`'d before calling this (a `shutdown()` racing a `close()`
/// on an already-reused fd is not safe); a mutex-protected active-connection
/// registry that the owning thread removes itself from strictly BEFORE its
/// own `hostClose` call (never after) gives exactly that guarantee.
@experimental
pub func hostShutdown(c: in Conn): Unit {
  val _ = rtShutdown(c.fd, 2)
}

// =====================================================================
// Client TLS (N9.4, issue #6105).
// =====================================================================
// A trust PEM that does not parse is a rejected configuration, not a handshake
// failure (the same check, and the same error, as the dotnet and JVM kernels).
func trustPemProblem(trust: in Tls.TlsClientTrust): Option[TcpError] {
  val caPem = match trust {
    case Tls.TlsTrustExclusive(pem) -> pem
    case Tls.TlsTrustAdditive(pem) -> pem
    case _ -> return None
  }
  match Tls.Certificate.fromPem(caPem) {
    case Err(e) -> Some(value = TlsConfigInvalid(message = "client trust CA: " + Tls.TlsError.message(e)))
    case Ok(_) -> None
  }
}

@unsafe_ffi
func buildClientCtx(trust: in Tls.TlsClientTrust, minVersionNum: in Int): Result[Long, TcpError] {
  match trust {
    case Tls.TlsTrustInsecure -> {
      val emptyC = toC("")
      val ctx = rtTlsClientNew(emptyC, minVersionNum, 1)
      freeC(emptyC)
      if ctx != 0i64 {
        Ok(value = ctx)
      } else {
        Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
      }
    }
    case Tls.TlsTrustSystemDefault -> {
      val emptyC = toC("")
      val ctx = rtTlsClientNew(emptyC, minVersionNum, 0)
      freeC(emptyC)
      if ctx != 0i64 {
        Ok(value = ctx)
      } else {
        Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
      }
    }
    case Tls.TlsTrustExclusive(caPem) -> {
      val caC = toC(caPem)
      val ctx = rtTlsClientNew(caC, minVersionNum, 0)
      freeC(caC)
      if ctx != 0i64 {
        Ok(value = ctx)
      } else {
        Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
      }
    }
    case Tls.TlsTrustAdditive(caPem) -> {
      val caC = toC(caPem)
      val ctx = rtTlsClientNewAdditive(caC, minVersionNum, 0)
      freeC(caC)
      if ctx != 0i64 {
        Ok(value = ctx)
      } else {
        Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
      }
    }
  }
}

@unsafe_ffi
func applyClientIdentity(ctx: in Long, clientIdentity: in Option[Tls.Identity]): Result[Unit, TcpError] {
  match clientIdentity {
    case None -> Ok(value = ())
    case Some(id) -> {
      val handle: TlsHost.CertHandle = Tls.Identity.rawHandle(id)
      val keyPem = match handle.keyPem {
        case Some(k) -> k
        // Std.Tls only ever constructs an Identity's handle via
        // hostIdentityFromPemBytes, which always populates keyPem — a
        // certificate-only handle can never reach here through Identity's
        // type (invariant violation, not a user-reachable error). Mirrors
        // buildServerCtx's identical guard above.
        case None -> panic("Std.TcpHost: client Identity has no private key (invariant violation)")
      }
      val certC = toC(handle.certPem)
      val keyC = toC(keyPem)
      val rc = rtTlsClientSetIdentity(ctx, certC, keyC)
      freeC(keyC)
      freeC(certC)
      if rc == 0 {
        Ok(value = ())
      } else {
        Err(error = TlsHandshakeFailed(message = rtLastErrorString()))
      }
    }
  }
}

/// Dial `host`:`port` and terminate TLS on the connection as a client,
/// using `trust` for certificate verification, `clientIdentity` for mTLS
/// (`None` presents no client certificate), `minVersion` for the minimum
/// negotiated TLS protocol version, and `alpnCsv` to advertise ALPN
/// protocols (e.g. `"h2,http/1.1"`, most preferred first; `""` disables
/// ALPN). `host` is used for BOTH the socket dial (`hostConnect`'s
/// `getaddrinfo` resolution) and SNI / RFC 6125 hostname verification — the
/// ordinary case where the URL authority names the peer directly.
/// `connectTimeoutMs` bounds the connect as `hostConnect`'s does (`0` = the
/// operating system's own limit); the handshake itself is bounded by
/// `hostSetIoTimeout` once the plain connection exists, so a caller that
/// needs a handshake limit dials with `hostConnect`, sets the timeout and
/// calls `hostUpgradeClientTls`. A connect failure is
/// `Err(TransportFailed(...))`; a handshake failure (including hostname
/// mismatch, or `TlsTrustInsecure` misuse — see the seam's own fail-closed
/// guard) is `Err(TlsHandshakeFailed(...))`. The signature is the same on
/// every target.
@experimental
pub func hostConnectTls(
  host: in String,
  port: in Int,
  trust: in Tls.TlsClientTrust,
  clientIdentity: in Option[Tls.Identity],
  minVersion: in Tls.TlsVersion,
  alpnCsv: in String,
  connectTimeoutMs: in Int,
): Result[Conn, TcpError]
  requires: connectTimeoutMs >= 0
{
  match hostConnect(host, port, connectTimeoutMs) {
    case Err(e) -> Err(error = e)
    case Ok(plain) -> hostUpgradeClientTls(plain, host, trust, clientIdentity, minVersion, alpnCsv)
  }
}

/// Terminate TLS on an already-connected plain connection, as a client
/// (the connect/upgrade split mirrors `hostAcceptTls`/
/// `hostUpgradeServerTls`'s server-side shape). `sniHost` is the name sent
/// as SNI and verified against the peer's certificate (RFC 6125) — see
/// `hostConnectTls`'s doc comment for the ordinary case where it equals the
/// dial host. The underlying socket is closed on every failure path so a
/// rejected handshake never leaks a connection. A socket timeout set with
/// `hostSetIoTimeout` bounds each socket operation of the handshake.
@experimental
pub func hostUpgradeClientTls(
  conn: in Conn,
  sniHost: in String,
  trust: in Tls.TlsClientTrust,
  clientIdentity: in Option[Tls.Identity],
  minVersion: in Tls.TlsVersion,
  alpnCsv: in String,
): Result[Conn, TcpError] {
  match upgradeClientTls(conn, sniHost, trust, clientIdentity, minVersion, alpnCsv, false, 0i64, 0 - 1) {
    case Ok(c) -> Ok(value = c)
    case Err(e) -> Err(error = boundedAsTcpError(e))
  }
}

// =====================================================================
// Bounded operations (#9090).
//
// The functions above block until the socket is ready, or until the
// inactivity timeout `hostSetIoTimeout` set passes. A request has two other
// limits: a point in time by which it must be over, whatever the peer does,
// and a cancellation that must stop it at once. The `*Bounded` forms take
// both, as an absolute deadline on the clock of `Std.Time.monotonicNanos()`
// (`0i64` = none) and the read end of a wake pipe (`-1` = none;
// `hostWakePipeNew`), and say which of them ended the operation. A connect
// timeout is `hostConnectBounded(host, port, monotonicNanos() + limit, -1)`;
// a limit on the client handshake, or separate limits for a read and a
// write, are the same call with the deadline each one should have.
//
// They exist for `Std.HttpHost`'s native client. After `BoundDeadlinePassed`
// or `BoundInterrupted` the connection may hold half a message: close it.
// =====================================================================
/// Why a bounded operation did not complete.
@experimental
pub union BoundedError {
  // The deadline passed first. The monotonic clock has reached it by the
  // time this is reported, so a token built on the same deadline already
  // reads as cancelled.
  case BoundDeadlinePassed
  // The wake pipe was signalled first.
  case BoundInterrupted
  // The operation itself failed, as its unbounded form would.
  case BoundFailed(error: TcpError)
}

/// Human-readable message for a BoundedError.
@pure
@experimental
pub func BoundedError.message(e: in BoundedError): String {
  match e {
    case BoundDeadlinePassed -> "timed out"
    case BoundInterrupted -> "interrupted"
    case BoundFailed(error) -> TcpError.message(error)
  }
}

func boundedAsTcpError(e: in BoundedError): TcpError {
  match e {
    case BoundFailed(error) -> error
    case BoundDeadlinePassed -> TransportFailed(message = "timed out")
    case BoundInterrupted -> TransportFailed(message = "interrupted")
  }
}

/// The error for a bounded status other than done; `failed` builds the error
/// for the plain failure from the seam's message.
func boundedFailure(status: in Int, failed: in TcpError): BoundedError {
  if status == boundedDeadline {
    BoundDeadlinePassed
  } else if status == boundedInterrupted {
    BoundInterrupted
  } else {
    BoundFailed(error = failed)
  }
}

/// A pipe whose read end a bounded operation watches: signalling it from any
/// thread interrupts the operation. Close it with `hostWakePipeClose` once
/// no operation uses it.
@experimental
pub record WakePipe {
  readFd: Int
  writeFd: Int
}

@unsafe_ffi
@experimental
pub func hostWakePipeNew(): Result[WakePipe, TcpError] {
  var readFd: Int = 0 - 1
  var writeFd: Int = 0 - 1
  if rtSockWakePipeNew(nativeAddrOf(readFd), nativeAddrOf(writeFd)) == 0 {
    Ok(value = WakePipe(readFd = readFd, writeFd = writeFd))
  } else {
    Err(error = TransportFailed(message = rtLastErrorString()))
  }
}

/// The descriptor to pass as a bounded operation's `wakeFd`.
@experimental
pub func hostWakePipeReadFd(p: in WakePipe): Int {
  p.readFd
}

/// The descriptor a signaller writes to (`lyric_cancel_wake_register`).
@experimental
pub func hostWakePipeWriteFd(p: in WakePipe): Int {
  p.writeFd
}

/// Interrupt every bounded operation watching `p`, now and from now on.
@experimental
pub func hostWakePipeSignal(p: in WakePipe): Unit {
  val _ = rtSockWakePipeSignal(p.writeFd)
}

@experimental
pub func hostWakePipeClose(p: in WakePipe): Unit {
  val _r = rtSockClose(p.readFd)
  val _w = rtSockClose(p.writeFd)
}

// `hostConnect`'s limited form: the connect is over by `connectTimeoutMs` from
// now, name resolution included, and a deadline that passes first is
// `TransportFailed("connect timed out ...")`.
func hostConnectLimited(host: in String, port: in Int, connectTimeoutMs: in Int): Result[Conn, TcpError] {
  val deadline = Time.monotonicNanos() + connectTimeoutMs.toLong() * 1000000i64
  match hostConnectBounded(host, port, deadline, 0 - 1) {
    case Ok(c) -> Ok(value = c)
    case Err(BoundDeadlinePassed) -> Err(
      error = TransportFailed(
        message = "connect timed out after " + connectTimeoutMs.toString() +
          " ms"
      )
    )
    case Err(BoundInterrupted) -> Err(error = TransportFailed(message = "connect interrupted"))
    case Err(BoundFailed(e)) -> Err(error = e)
  }
}

/// `hostConnect` within the limits, name resolution included.
@unsafe_ffi
@experimental
pub func hostConnectBounded(
  host: in String, port: in Int, deadlineNanos: in Long, wakeFd: in Int
): Result[Conn, BoundedError] {
  val c = toC(host)
  val fd = rtSockConnectBounded(c, port, deadlineNanos, wakeFd)
  freeC(c)
  if fd >= 0 {
    Ok(value = Conn(fd = fd, tlsConnHandle = 0i64, alpn = ""))
  } else if fd == 0 - 2 {
    Err(error = BoundDeadlinePassed)
  } else if fd == 0 - 3 {
    Err(error = BoundInterrupted)
  } else {
    Err(error = BoundFailed(error = TransportFailed(message = rtLastErrorString())))
  }
}

/// `hostUpgradeClientTls` within the limits: the whole handshake, however
/// many records the peer splits it into, is over by the deadline. The socket
/// is closed on every failure path.
@experimental
pub func hostUpgradeClientTlsBounded(
  conn: in Conn,
  sniHost: in String,
  trust: in Tls.TlsClientTrust,
  clientIdentity: in Option[Tls.Identity],
  minVersion: in Tls.TlsVersion,
  alpnCsv: in String,
  deadlineNanos: in Long,
  wakeFd: in Int,
): Result[Conn, BoundedError] {
  upgradeClientTls(conn, sniHost, trust, clientIdentity, minVersion, alpnCsv, true, deadlineNanos, wakeFd)
}

// The offer list as the seam receives it: names trimmed, empty names dropped,
// most preferred first, so every target treats `" h2, ,http/1.1"` the same.
func normalizedAlpn(alpnCsv: in String): String {
  val names: List[String] = newList()
  val parts = Str.split(alpnCsv, ",")
  var i = 0
  while i < parts.length {
    val name = Str.trim(parts[i])
    if name.length > 0 {
      names.add(name)
    }
    i = i + 1
  }
  Str.joinList(",", names)
}

@unsafe_ffi
func upgradeClientTls(
  conn: in Conn,
  sniHost: in String,
  trust: in Tls.TlsClientTrust,
  clientIdentity: in Option[Tls.Identity],
  minVersion: in Tls.TlsVersion,
  alpnCsv: in String,
  bounded: in Bool,
  deadlineNanos: in Long,
  wakeFd: in Int,
): Result[Conn, BoundedError] {
  val minVersionNum = tlsVersionNumber(minVersion)
  match trustPemProblem(trust) {
    case Some(e) -> {
      val _ = rtSockClose(conn.fd)
      return Err(error = BoundFailed(error = e))
    }
    case None -> ()
  }
  match buildClientCtx(trust, minVersionNum) {
    case Err(e) -> {
      val _ = rtSockClose(conn.fd)
      Err(error = BoundFailed(error = e))
    }
    case Ok(ctx) -> match applyClientIdentity(ctx, clientIdentity) {
      case Err(e) -> {
        rtTlsCtxFree(ctx)
        val _ = rtSockClose(conn.fd)
        Err(error = BoundFailed(error = e))
      }
      case Ok(_) -> {
        val sniC = toC(sniHost)
        val alpnC = toC(normalizedAlpn(alpnCsv))
        var status: Int = 0
        val tlsConn = if bounded {
          rtPtrToLong(
            rtTlsClientConnectBoundedRaw(rtLongToPtr(ctx), conn.fd, sniC, alpnC, deadlineNanos, wakeFd, nativeAddrOf(status))
          )
        } else {
          rtTlsClientConnect(ctx, conn.fd, sniC, alpnC)
        }
        freeC(alpnC)
        freeC(sniC)
        rtTlsCtxFree(ctx)
        if tlsConn == 0i64 {
          val msg = rtLastErrorString()
          val _ = rtSockClose(conn.fd)
          Err(error = boundedFailure(status, TlsHandshakeFailed(message = msg)))
        } else {
          val alpn = rtTlsAlpnString(tlsConn)
          Ok(value = Conn(fd = conn.fd, tlsConnHandle = tlsConn, alpn = alpn))
        }
      }
    }
  }
}

/// `hostRead` within the limits. An empty slice is the end of the stream.
@unsafe_ffi
@experimental
pub func hostReadBounded(
  c: in Conn, maxBytes: in Int, deadlineNanos: in Long, wakeFd: in Int
): Result[slice[Byte], BoundedError]
  requires: maxBytes > 0
{
  var status: Int = 0
  val bytes = if c.tlsConnHandle != 0i64 {
    rtTlsReadBytesBoundedRaw(
      rtLongToPtr(c.tlsConnHandle),
      c.fd,
      maxBytes.toLong(),
      deadlineNanos,
      wakeFd,
      nativeAddrOf(status)
    )
  } else {
    rtSockReadBytesBounded(c.fd, maxBytes.toLong(), deadlineNanos, wakeFd, nativeAddrOf(status))
  }
  if status == boundedDone {
    Ok(value = bytes)
  } else {
    Err(error = boundedFailure(status, TransportFailed(message = rtLastErrorString())))
  }
}

/// Why a deadline-bounded read did not return bytes.
@experimental
pub union ReadDeadlineError {
  // The deadline passed before a byte arrived. Nothing was consumed: the
  // connection (plain or TLS) stays usable for further reads and writes.
  case ReadDeadlinePassed
  // The read itself failed, as `hostRead`'s would.
  case ReadFailed(error: TcpError)
}

/// Human-readable message for a ReadDeadlineError.
@pure
@experimental
pub func ReadDeadlineError.message(e: in ReadDeadlineError): String {
  match e {
    case ReadDeadlinePassed -> "read deadline passed"
    case ReadFailed(error) -> TcpError.message(error)
  }
}

/// `hostRead` that gives up at `deadlineNanos`, an absolute point on the
/// `Std.Time.monotonicNanos()` clock (`0i64` = no deadline, exactly
/// `hostRead`). The portable form of `hostReadBounded` without a wake pipe:
/// the same signature and contract on every target. A deadline that has
/// already passed still lets the read collect bytes that have arrived. On
/// `ReadDeadlinePassed` nothing was consumed and the connection is intact, so a
/// driver can poll with a short deadline to notice a per-call deadline or a
/// close request and read again.
@experimental
pub func hostReadDeadline(c: in Conn, maxBytes: in Int, deadlineNanos: in Long): Result[slice[Byte], ReadDeadlineError]
  requires: maxBytes > 0
{
  match hostReadBounded(c, maxBytes, deadlineNanos, 0 - 1) {
    case Ok(b) -> Ok(value = b)
    case Err(e) -> match e {
      case BoundDeadlinePassed -> Err(error = ReadDeadlinePassed)
      case BoundInterrupted -> Err(error = ReadFailed(error = TransportFailed(message = "interrupted")))
      case BoundFailed(error) -> Err(error = ReadFailed(error = error))
    }
  }
}

/// `hostWrite` within the limits. Part of `bytes` may have been sent when
/// the result is an error.
@experimental
pub func hostWriteBounded(
  c: in Conn, bytes: in slice[Byte], deadlineNanos: in Long, wakeFd: in Int
): Result[Unit, BoundedError] {
  val status = if c.tlsConnHandle != 0i64 {
    rtTlsWriteBytesBoundedRaw(rtLongToPtr(c.tlsConnHandle), c.fd, bytes, deadlineNanos, wakeFd)
  } else {
    rtSockWriteBytesBounded(c.fd, bytes, deadlineNanos, wakeFd)
  }
  if status == boundedDone {
    Ok(value = ())
  } else {
    Err(error = boundedFailure(status, TransportFailed(message = rtLastErrorString())))
  }
}

//! Testing.Ws — mocks for the `lyric-ws` interfaces (`Ws.WsRegistry` and
//! `Ws.WsHandler`) and the drivers that play a client's side of a connection.
//!
//! Two directions are covered:
//!
//! - Code that pushes frames out takes a `Ws.WsRegistry`.  `MockWsRegistry`
//!   keeps the set of open connections and records every frame it is asked to
//!   deliver and every close it is asked to perform, so a test asserts on them
//!   with `sentFrames`, `broadcastFrames` and `closeRequests`.
//! - Code that receives frames is a `Ws.WsHandler`.  The drivers `connect`,
//!   `receive` and `disconnect` deliver a connection opening, an inbound frame
//!   and a close to that handler (yours, or a `MockWsHandler` that records what
//!   it was given), updating the registry the way the server's kernel does:
//!   `onOpen` after the connection is registered, `onClose` after it is gone,
//!   and a handler that answers `Err` from `onOpen` or `onMessage` has that
//!   error passed to its own `onError`, as `Ws.createEndpoint` does; the
//!   connection stays open.
//!
//! It is a separate package from `Testing` so that `import Testing` does not
//! pull `lyric-ws` (and its dependencies) into code that does not use it.
//! `Testing.TestContext` does not carry a Ws mock for the same reason, and
//! because adding a field to that `@stable` record would break every program
//! that builds one by hand.
//!
//! Like every mock in this library these are NOT thread-safe, and no real
//! socket is involved.
@runtime_checked
@io
package Testing.Ws

import Std.Core
import Std.Collections
import Ws
import Ws.Frame as WsFrame

// ─── Records ─────────────────────────────────────────────────────────────────
/// One frame delivered to a connection.
@stable(since = "0.2")
pub record SentFrame {
  connectionId: String
  msg: Ws.WsMessage
}

/// One close the registry was asked to perform.
@stable(since = "0.2")
pub record CloseRequest {
  connectionId: String
  code: Ws.WsCloseCode
  reason: String
}

// ─── MockWsRegistry ──────────────────────────────────────────────────────────
/// In-memory `Ws.WsRegistry`.
///
/// It starts with no connections: `connect` (or `addConnection`) registers
/// one.  `send` and `close` to a connection that is not registered answer
/// `Err` with the codes the real registry uses (`SEND_FAILED`,
/// `CLOSE_FAILED`), `close` refuses a code that may not be sent
/// (`INVALID_CLOSE_CODE`, `WsFrame.isSendableCloseCode`), and `broadcast`
/// delivers to every registered connection.
@stable(since = "0.2")
pub ref record MockWsRegistry {
  var connected: List[String]
  var sent: List[SentFrame]
  var broadcasts: List[Ws.WsMessage]
  var closes: List[CloseRequest]
  var paths: Map[String, String]
}

/// Create a registry with no connections.
@stable(since = "0.2")
pub func newMockWsRegistry(): MockWsRegistry {
  return MockWsRegistry(
    connected = newList(),
    sent = newList(),
    broadcasts = newList(),
    closes = newList(),
    paths = newMap()
  )
}

func wsListHas(items: in List[String], wanted: in String): Bool {
  for it in items.toArray() {
    if it == wanted {
      return true
    }
  }
  return false
}

func wsDropConnection(registry: in MockWsRegistry, connectionId: in String): Unit {
  val kept: List[String] = newList()
  for id in registry.connected.toArray() {
    if id != connectionId {
      kept.add(id)
    }
  }
  registry.connected = kept
}

func wsCloseCodeInt(code: in Ws.WsCloseCode): Int {
  match code {
    case Normal(c) -> c
    case GoingAway -> 1001
    case ProtocolError -> 1002
    case PolicyViolation -> 1008
    case InternalError -> 1011
  }
}

impl Ws.WsRegistry for MockWsRegistry {
  func send(connectionId: in String, msg: in Ws.WsMessage): Result[Unit, Ws.WsError] {
    if not wsListHas(self.connected, connectionId) {
      return Err(
        Ws.WsError(
          message = "no such connection: " + connectionId,
          code = "SEND_FAILED",
          connectionId = connectionId
        )
      )
    }
    self.sent.add(SentFrame(connectionId = connectionId, msg = msg))
    return Ok(())
  }
  func broadcast(msg: in Ws.WsMessage): Result[Unit, Ws.WsError] {
    self.broadcasts.add(msg)
    for id in self.connected.toArray() {
      self.sent.add(SentFrame(connectionId = id, msg = msg))
    }
    return Ok(())
  }
  func close(connectionId: in String, code: in Ws.WsCloseCode, reason: in String): Result[Unit, Ws.WsError] {
    val codeInt = wsCloseCodeInt(code)
    if not WsFrame.isSendableCloseCode(codeInt) {
      return Err(
        Ws.WsError(
          message = "close code " + codeInt.toString() + " may not be sent: use 1000-4999 except 1004-1006 and 1015",
          code = "INVALID_CLOSE_CODE",
          connectionId = connectionId
        )
      )
    }
    if not wsListHas(self.connected, connectionId) {
      return Err(
        Ws.WsError(
          message = "no such connection: " + connectionId,
          code = "CLOSE_FAILED",
          connectionId = connectionId
        )
      )
    }
    self.closes.add(CloseRequest(connectionId = connectionId, code = code, reason = reason))
    wsDropConnection(self, connectionId)
    return Ok(())
  }
  func connectionCount(): Int {
    return self.connected.count
  }
  func isConnected(connectionId: in String): Bool {
    return wsListHas(self.connected, connectionId)
  }
}

/// Register `connectionId` as open without involving a handler.
@stable(since = "0.2")
pub func addConnection(registry: in MockWsRegistry, connectionId: in String): Unit
  requires: connectionId.length > 0
{
  if not wsListHas(registry.connected, connectionId) {
    registry.connected.add(connectionId)
  }
}

/// Every frame delivered to a connection, in order: direct `send`s, and one
/// entry per registered connection for each `broadcast`.
@stable(since = "0.2")
pub func sentFrames(registry: in MockWsRegistry): slice[SentFrame] {
  return registry.sent.toArray()
}

/// The frames delivered to `connectionId`, in order.
@stable(since = "0.2")
pub func framesTo(registry: in MockWsRegistry, connectionId: in String): slice[Ws.WsMessage] {
  val acc: List[Ws.WsMessage] = newList()
  for f in registry.sent.toArray() {
    if f.connectionId == connectionId {
      acc.add(f.msg)
    }
  }
  return acc.toArray()
}

/// The messages passed to `broadcast`, in order.
@stable(since = "0.2")
pub func broadcastFrames(registry: in MockWsRegistry): slice[Ws.WsMessage] {
  return registry.broadcasts.toArray()
}

/// Every close the registry was asked to perform, in order.
@stable(since = "0.2")
pub func closeRequests(registry: in MockWsRegistry): slice[CloseRequest] {
  return registry.closes.toArray()
}

/// The text of every `Text` frame delivered to `connectionId`, in order.
@stable(since = "0.2")
pub func textTo(registry: in MockWsRegistry, connectionId: in String): slice[String] {
  val acc: List[String] = newList()
  for m in framesTo(registry, connectionId) {
    match m {
      case Text(text) -> acc.add(text)
      case _ -> ()
    }
  }
  return acc.toArray()
}

// ─── MockWsHandler ───────────────────────────────────────────────────────────
/// A `Ws.WsHandler` that records every callback and answers `Ok`, or `Err`
/// after `failMessages`.  Use it where a test needs a handler to observe the
/// server's side, or to check the drivers; test your own handler by passing it
/// to `connect`, `receive` and `disconnect` instead.
@stable(since = "0.2")
pub ref record MockWsHandler {
  var opened: List[String]
  var messages: List[Ws.WsMessage]
  var messageIds: List[String]
  var closed: List[String]
  var closeCodes: List[Ws.WsCloseCode]
  var errors: List[Ws.WsError]
  var failOpen: Bool
  var failMessage: Bool
}

/// Create a handler that records and answers `Ok`.
@stable(since = "0.2")
pub func newMockWsHandler(): MockWsHandler {
  return MockWsHandler(
    opened = newList(),
    messages = newList(),
    messageIds = newList(),
    closed = newList(),
    closeCodes = newList(),
    errors = newList(),
    failOpen = false,
    failMessage = false
  )
}

/// Make `onOpen` answer `Err`.
@stable(since = "0.2")
pub func failOpens(handler: in MockWsHandler, fail: in Bool): Unit {
  handler.failOpen = fail
}

/// Make `onMessage` answer `Err`.
@stable(since = "0.2")
pub func failMessages(handler: in MockWsHandler, fail: in Bool): Unit {
  handler.failMessage = fail
}

impl Ws.WsHandler for MockWsHandler {
  func onOpen(ctx: in Ws.WsContext): Result[Unit, Ws.WsError] {
    self.opened.add(ctx.connectionId)
    if self.failOpen {
      return Err(Ws.WsError(message = "mock onOpen failure", code = "MOCK_OPEN_FAILED", connectionId = ctx.connectionId))
    }
    return Ok(())
  }
  func onMessage(ctx: in Ws.WsContext, msg: in Ws.WsMessage): Result[Unit, Ws.WsError] {
    self.messages.add(msg)
    self.messageIds.add(ctx.connectionId)
    if self.failMessage {
      return Err(
        Ws.WsError(message = "mock onMessage failure", code = "MOCK_MESSAGE_FAILED", connectionId = ctx.connectionId)
      )
    }
    return Ok(())
  }
  func onClose(ctx: in Ws.WsContext, code: in Ws.WsCloseCode): Unit {
    self.closed.add(ctx.connectionId)
    self.closeCodes.add(code)
  }
  func onError(ctx: in Ws.WsContext, error: in Ws.WsError): Unit {
    self.errors.add(error)
  }
}

/// The connection ids `onOpen` was called for, in order.
@stable(since = "0.2")
pub func openedIds(handler: in MockWsHandler): slice[String] {
  return handler.opened.toArray()
}

/// The messages `onMessage` received, in order.
@stable(since = "0.2")
pub func receivedMessages(handler: in MockWsHandler): slice[Ws.WsMessage] {
  return handler.messages.toArray()
}

/// The text of every `Text` frame `onMessage` received, in order.
@stable(since = "0.2")
pub func receivedText(handler: in MockWsHandler): slice[String] {
  val acc: List[String] = newList()
  for m in handler.messages.toArray() {
    match m {
      case Text(text) -> acc.add(text)
      case _ -> ()
    }
  }
  return acc.toArray()
}

/// The connection ids `onClose` was called for, in order.
@stable(since = "0.2")
pub func closedIds(handler: in MockWsHandler): slice[String] {
  return handler.closed.toArray()
}

/// The close codes `onClose` received, in order.
@stable(since = "0.2")
pub func closeCodesSeen(handler: in MockWsHandler): slice[Ws.WsCloseCode] {
  return handler.closeCodes.toArray()
}

/// The errors `onError` received, in order.
@stable(since = "0.2")
pub func errorsSeen(handler: in MockWsHandler): slice[Ws.WsError] {
  return handler.errors.toArray()
}

// ─── Drivers: the client's side ──────────────────────────────────────────────
// The context the server gives a handler after `onOpen`: the endpoint's path,
// no query, no remote address and no headers (see `Ws.WsContext`).
func laterContext(registry: in MockWsRegistry, connectionId: in String): Ws.WsContext {
  val path = if registry.paths.containsKey(connectionId) { registry.paths[connectionId] } else { "/" }
  return Ws.WsContext(connectionId = connectionId, path = path, query = "", remoteAddress = "", headers = newMap())
}

/// A client connects: `connectionId` is registered, then `handler.onOpen` is
/// called with the request `path`, `query` and `headers`.  If `onOpen` answers
/// `Err`, the error goes to `handler.onError` and is returned; the connection
/// stays open, as in `Ws.createEndpoint`.
@stable(since = "0.2")
pub func connect(
  registry: in MockWsRegistry,
  handler: in Ws.WsHandler,
  connectionId: in String,
  path: in String,
  query: in String,
  headers: in Map[String, String],
): Result[Unit, Ws.WsError]
  requires: connectionId.length > 0
{
  addConnection(registry, connectionId)
  registry.paths[connectionId] = path
  val ctx = Ws.WsContext(
    connectionId = connectionId,
    path = path,
    query = query,
    remoteAddress = "127.0.0.1",
    headers = headers
  )
  match handler.onOpen(ctx) {
    case Ok(_) -> return Ok(())
    case Err(e) -> {
      handler.onError(ctx, e)
      return Err(e)
    }
  }
}

/// A client connects to "/" with no query and no headers.
@stable(since = "0.2")
pub func connectSimple(
  registry: in MockWsRegistry, handler: in Ws.WsHandler, connectionId: in String
): Result[Unit, Ws.WsError]
  requires: connectionId.length > 0
{
  return connect(registry, handler, connectionId, "/", "", newMap())
}

/// A client sends `msg` on `connectionId`: `handler.onMessage` is called.  If
/// it answers `Err`, the error goes to `handler.onError` and is returned.  A
/// connection that is not open is an `Err` (`RECEIVE_FAILED`) and the handler
/// is not called.
@stable(since = "0.2")
pub func receive(
  registry: in MockWsRegistry, handler: in Ws.WsHandler, connectionId: in String, msg: in Ws.WsMessage
): Result[Unit, Ws.WsError] {
  if not registry.isConnected(connectionId) {
    return Err(
      Ws.WsError(
        message = "no such connection: " + connectionId,
        code = "RECEIVE_FAILED",
        connectionId = connectionId
      )
    )
  }
  val ctx = laterContext(registry, connectionId)
  match handler.onMessage(ctx, msg) {
    case Ok(_) -> return Ok(())
    case Err(e) -> {
      handler.onError(ctx, e)
      return Err(e)
    }
  }
}

/// A client sends a text frame.
@stable(since = "0.2")
pub func receiveText(
  registry: in MockWsRegistry, handler: in Ws.WsHandler, connectionId: in String, text: in String
): Result[Unit, Ws.WsError] {
  return receive(registry, handler, connectionId, Ws.WsMessage.Text(text = text))
}

/// A client closes the connection (or the transport drops): `connectionId` is
/// removed and `handler.onClose` is called with `code`.  Does nothing if the
/// connection is not open: the server delivers `onClose` once.
@stable(since = "0.2")
pub func disconnect(
  registry: in MockWsRegistry,
  handler: in Ws.WsHandler,
  connectionId: in String,
  code: in Ws.WsCloseCode,
): Unit {
  if registry.isConnected(connectionId) {
    val ctx = laterContext(registry, connectionId)
    wsDropConnection(registry, connectionId)
    handler.onClose(ctx, code)
  }
}

/// A transport-level error on `connectionId`: `handler.onError` is called with
/// a `TRANSPORT_ERROR`.  The connection stays open; call `disconnect` to end it.
@stable(since = "0.2")
pub func transportError(
  registry: in MockWsRegistry,
  handler: in Ws.WsHandler,
  connectionId: in String,
  message: in String,
): Unit {
  handler.onError(
    laterContext(registry, connectionId),
    Ws.WsError(message = message, code = "TRANSPORT_ERROR", connectionId = connectionId)
  )
}

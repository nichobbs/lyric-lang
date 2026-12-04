//! tests/ws_mock_tests.l — the `Testing.Ws` mocks: `MockWsRegistry` as the
//! `Ws.WsRegistry` a pushing component is given, and `MockWsHandler` plus the
//! `connect` / `receive` / `disconnect` drivers as a client of a handler.
@test_module
package Testing.WsMockTests

import Std.Core
import Std.Collections
import Std.Testing
import Ws
import Testing.Ws as TWs

// A component under test: it greets every new connection and echoes text.
ref record EchoHandler {
  var registry: TWs.MockWsRegistry
}

impl Ws.WsHandler for EchoHandler {
  func onOpen(ctx: in Ws.WsContext): Result[Unit, Ws.WsError] {
    return self.registry.send(ctx.connectionId, Ws.WsMessage.Text(text = "welcome " + ctx.connectionId))
  }
  func onMessage(ctx: in Ws.WsContext, msg: in Ws.WsMessage): Result[Unit, Ws.WsError] {
    match msg {
      case Text(text) -> {
        if text == "boom" {
          return Err(Ws.WsError(message = "refused", code = "REFUSED", connectionId = ctx.connectionId))
        }
        return self.registry.broadcast(Ws.WsMessage.Text(text = ctx.connectionId + ": " + text))
      }
      case _ -> return Ok(())
    }
  }
  func onClose(ctx: in Ws.WsContext, code: in Ws.WsCloseCode): Unit {
    val _ = self.registry.broadcast(Ws.WsMessage.Text(text = ctx.connectionId + " left"))
  }
  func onError(ctx: in Ws.WsContext, error: in Ws.WsError): Unit {
    ()
  }
}

func echo(registry: in TWs.MockWsRegistry): Ws.WsHandler {
  val h: Ws.WsHandler = EchoHandler(registry = registry)
  return h
}

test "a new registry has no connections" {
  val r = TWs.newMockWsRegistry()
  assertEqualInt(r.connectionCount(), 0, "no connections")
  assertTrue(not r.isConnected("c1"), "c1 is not connected")
}

test "send to an unknown connection is SEND_FAILED and records nothing" {
  val r = TWs.newMockWsRegistry()
  match r.send("c1", Ws.WsMessage.Text(text = "hi")) {
    case Err(e) -> assertEqual(e.code, "SEND_FAILED", "the real registry's code")
    case Ok(_) -> assertTrue(false, "send to an unknown connection must fail")
  }
  assertEqualInt(TWs.sentFrames(r).length, 0, "nothing was recorded")
}

test "send to a registered connection is recorded in order" {
  val r = TWs.newMockWsRegistry()
  TWs.addConnection(r, "c1")
  val _ = r.send("c1", Ws.WsMessage.Text(text = "one"))
  val _ = r.send("c1", Ws.WsMessage.Text(text = "two"))
  val texts = TWs.textTo(r, "c1")
  assertEqualInt(texts.length, 2, "two frames")
  assertEqual(texts[0], "one", "first")
  assertEqual(texts[1], "two", "second")
  assertEqualInt(TWs.sentFrames(r).length, 2, "the log holds both")
}

test "broadcast reaches every registered connection and is recorded once" {
  val r = TWs.newMockWsRegistry()
  TWs.addConnection(r, "a")
  TWs.addConnection(r, "b")
  val _ = r.broadcast(Ws.WsMessage.Text(text = "all"))
  assertEqualInt(TWs.broadcastFrames(r).length, 1, "one broadcast")
  assertEqualInt(TWs.textTo(r, "a").length, 1, "a received it")
  assertEqualInt(TWs.textTo(r, "b").length, 1, "b received it")
  assertEqualInt(TWs.sentFrames(r).length, 2, "one delivery per connection")
}

test "close removes the connection and is recorded with its code and reason" {
  val r = TWs.newMockWsRegistry()
  TWs.addConnection(r, "c1")
  match r.close("c1", Ws.WsCloseCode.GoingAway, "bye") {
    case Ok(_) -> ()
    case Err(e) -> assertTrue(false, "close failed: " + e.code)
  }
  assertTrue(not r.isConnected("c1"), "c1 is gone")
  assertEqualInt(r.connectionCount(), 0, "no connections left")
  val closes = TWs.closeRequests(r)
  assertEqualInt(closes.length, 1, "one close")
  assertEqual(closes[0].connectionId, "c1", "which connection")
  assertEqual(closes[0].reason, "bye", "the reason")
  match closes[0].code {
    case GoingAway -> ()
    case _ -> assertTrue(false, "the code")
  }
}

test "close of an unknown connection is CLOSE_FAILED and a reserved code is INVALID_CLOSE_CODE" {
  val r = TWs.newMockWsRegistry()
  match r.close("nope", Ws.WsCloseCode.Normal(code = 1000), "") {
    case Err(e) -> assertEqual(e.code, "CLOSE_FAILED", "unknown connection")
    case Ok(_) -> assertTrue(false, "close of an unknown connection must fail")
  }
  TWs.addConnection(r, "c1")
  match r.close("c1", Ws.WsCloseCode.Normal(code = 1005), "") {
    case Err(e) -> assertEqual(e.code, "INVALID_CLOSE_CODE", "1005 may not be sent")
    case Ok(_) -> assertTrue(false, "close code 1005 must be refused")
  }
  assertTrue(r.isConnected("c1"), "a refused close leaves the connection open")
  assertEqualInt(TWs.closeRequests(r).length, 0, "and records nothing")
}

test "connect registers the connection and delivers onOpen with the request" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  val headers: Map[String, String] = newMap()
  headers["x-token"] = "abc"
  match TWs.connect(r, h, "c1", "/chat", "room=1", headers) {
    case Ok(_) -> ()
    case Err(e) -> assertTrue(false, "connect failed: " + e.code)
  }
  assertTrue(r.isConnected("c1"), "registered")
  val opened = TWs.openedIds(h)
  assertEqualInt(opened.length, 1, "one open")
  assertEqual(opened[0], "c1", "which connection")
}

test "the handler under test sees inbound frames and can push through the registry" {
  val r = TWs.newMockWsRegistry()
  val h = echo(r)
  val _ = TWs.connectSimple(r, h, "c1")
  val _ = TWs.connectSimple(r, h, "c2")
  assertEqual(TWs.textTo(r, "c1")[0], "welcome c1", "c1 was greeted")
  val _ = TWs.receiveText(r, h, "c1", "hello")
  assertEqual(TWs.textTo(r, "c2")[1], "c1: hello", "c2 got the echo")
  assertEqualInt(TWs.broadcastFrames(r).length, 1, "one broadcast")
  TWs.disconnect(r, h, "c1", Ws.WsCloseCode.Normal(code = 1000))
  assertTrue(not r.isConnected("c1"), "c1 is gone")
  val last = TWs.broadcastFrames(r)
  assertEqualInt(last.length, 2, "the handler announced the departure")
}

test "receive on a connection that is not open is RECEIVE_FAILED and the handler is not called" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  match TWs.receiveText(r, h, "ghost", "hi") {
    case Err(e) -> assertEqual(e.code, "RECEIVE_FAILED", "code")
    case Ok(_) -> assertTrue(false, "must fail")
  }
  assertEqualInt(TWs.receivedMessages(h).length, 0, "onMessage was not called")
}

test "a handler error goes to its onError and the connection stays open" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  val _ = TWs.connectSimple(r, h, "c1")
  TWs.failMessages(h, true)
  match TWs.receiveText(r, h, "c1", "x") {
    case Err(e) -> assertEqual(e.code, "MOCK_MESSAGE_FAILED", "the handler's error is returned")
    case Ok(_) -> assertTrue(false, "the handler failed, so must the driver")
  }
  val errs = TWs.errorsSeen(h)
  assertEqualInt(errs.length, 1, "onError got it")
  assertEqual(errs[0].code, "MOCK_MESSAGE_FAILED", "the same error")
  assertTrue(r.isConnected("c1"), "the connection is still open")
}

test "a failing onOpen is reported to onError and the connection stays registered" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  TWs.failOpens(h, true)
  match TWs.connectSimple(r, h, "c1") {
    case Err(e) -> assertEqual(e.code, "MOCK_OPEN_FAILED", "code")
    case Ok(_) -> assertTrue(false, "must fail")
  }
  assertEqualInt(TWs.errorsSeen(h).length, 1, "onError got it")
  assertTrue(r.isConnected("c1"), "registered")
}

test "disconnect delivers onClose once with the code" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  val _ = TWs.connectSimple(r, h, "c1")
  TWs.disconnect(r, h, "c1", Ws.WsCloseCode.GoingAway)
  TWs.disconnect(r, h, "c1", Ws.WsCloseCode.GoingAway)
  assertEqualInt(TWs.closedIds(h).length, 1, "onClose ran once")
  assertEqual(TWs.closedIds(h)[0], "c1", "for c1")
  match TWs.closeCodesSeen(h)[0] {
    case GoingAway -> ()
    case _ -> assertTrue(false, "the code the client closed with")
  }
  assertEqualInt(r.connectionCount(), 0, "no connections left")
}

test "transportError reaches onError and leaves the connection open" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  val _ = TWs.connectSimple(r, h, "c1")
  TWs.transportError(r, h, "c1", "reset")
  assertEqual(TWs.errorsSeen(h)[0].code, "TRANSPORT_ERROR", "code")
  assertEqual(TWs.errorsSeen(h)[0].message, "reset", "message")
  assertTrue(r.isConnected("c1"), "still open")
}

test "receivedText lists the text frames the handler received" {
  val r = TWs.newMockWsRegistry()
  val h = TWs.newMockWsHandler()
  val _ = TWs.connectSimple(r, h, "c1")
  val _ = TWs.receiveText(r, h, "c1", "a")
  val _ = TWs.receive(r, h, "c1", Ws.WsMessage.Ping)
  val _ = TWs.receiveText(r, h, "c1", "b")
  val texts = TWs.receivedText(h)
  assertEqualInt(texts.length, 2, "two text frames")
  assertEqual(texts[0], "a", "first")
  assertEqual(texts[1], "b", "second")
  assertEqualInt(TWs.receivedMessages(h).length, 3, "the ping counts as a message")
}

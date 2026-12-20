//! msg_a.l - a `Msg` that is a union.
package MsgA

import Util

pub union Msg {
  case Ping
  case Text(body: String)
}

pub func describe(m: in Msg): String {
  val h = Util.hold(m, 1)
  match h.value {
    case Ping -> "ping"
    case Text(b) -> "text:" + b
  }
}

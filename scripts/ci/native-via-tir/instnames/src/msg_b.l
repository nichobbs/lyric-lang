//! msg_b.l - a `Msg` that is a record of a different layout.
package MsgB

import Util

pub record Msg {
  id: Long
  flag: Bool
  name: String
}

pub func describe(m: in Msg): String {
  val h = Util.hold(m, 2)
  h.value.name + ":" + toString(h.value.id) + ":" + toString(Util.countOf(h))
}

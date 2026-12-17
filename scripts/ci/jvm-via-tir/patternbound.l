//! patternbound.l - a payload bound by a pattern keeps its static type on the JVM (#9398, #9399, #9515): a field store through the
//! `ref record` bound by `case Some(p)`, `List[slice[Byte]].add` of a `Result[slice[Byte], String]` payload, and `.length` of a
//! `slice[Byte]` read through a pattern-bound `Some(b)` and through a record field.
package PatternBoundViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

ref record Conn {
  var closed: Bool
  var uses: Int
}

record Msg {
  body: slice[Byte]
}

func decode(n: in Int): Result[slice[Byte], String] {
  if n > 0 {
    Ok(value = [1u8, 2u8, 3u8])
  } else {
    Err(error = "bad")
  }
}

func bodyLength(o: in Option[Msg]): Int {
  match o {
    case Some(m) -> m.body.length
    case None -> -1
  }
}

func main(): Unit {
  val conns: Map[Int, Conn] = newMap()
  conns.set(1, Conn(closed = false, uses = 0))
  match mapGet(conns, 1) {
    case Some(c) -> {
      c.closed = true
      c.uses = c.uses + 2
    }
    case None -> ()
  }
  match mapGet(conns, 1) {
    case Some(c) -> Console.println(toString(c.closed) + " " + toString(c.uses))
    case None -> Console.println("none")
  }
  val got: List[slice[Byte]] = newList()
  match decode(1) {
    case Ok(b) -> got.add(b)
    case Err(e) -> Console.println(e)
  }
  match decode(0) {
    case Ok(b) -> got.add(b)
    case Err(e) -> Console.println(e)
  }
  Console.println(toString(got.count))
  val o: Option[slice[Byte]] = Some(value = got[0])
  match o {
    case Some(b) -> Console.println(toString(b.length))
    case None -> Console.println("none")
  }
  Console.println(toString(bodyLength(Some(value = Msg(body = got[0])))))
}

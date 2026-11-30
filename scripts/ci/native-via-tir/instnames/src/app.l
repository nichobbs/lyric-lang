//! app.l - entry package of the instance-naming fixture.
package App

import Std.Core
import Std.Console as Console
import MsgA
import MsgB

func main(): Unit {
  println(MsgA.describe(MsgA.Text(body = "hi")))
  println(MsgA.describe(MsgA.Ping))
  println(MsgB.describe(MsgB.Msg(id = 7, flag = true, name = "b")))
}

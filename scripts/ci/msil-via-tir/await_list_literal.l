//! await_list_literal.l - an `await` in the first element of a list or slice literal lowers from the typed IR (docs/70 phase 4c part 22,
//! #10044): the await-hoist pass binds the awaiting element ahead of the literal, whose list is created before its elements.
package AwaitListLiteralViaTirMsil

import Std.Core
import Std.Collections
import Std.Task

async func five(): Int {
  await Std.Task.delay(1)
  5
}

async func sliceFirst(): Int {
  val xs = [await five(), 1]
  xs[0] + xs[1]
}

async func listFirst(): Int {
  val xs: List[Option[Int]] = [Some(await five()), None]
  xs.count
}

async func inLoop(): Int {
  var t = 0
  for o in [Some(await five()), None, Some(1)] {
    match o {
      case Some(v) -> {
        t = t + v
      }
      case None -> ()
    }
  }
  t
}

func main(): Int {
  println(await sliceFirst())
  println(await listFirst())
  println(await inLoop())
  0
}

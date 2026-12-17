//! async_fields_exceed.l - an `async func` whose typed-IR state machine needs more fields than the AST pre-scan predicts (a loop keeps every
//! local and every pattern binding live across the suspension): the bridge reruns the build with the exact count as the prediction (D1490),
//! so the function lowers from the typed IR with no fallback and no strict refusal.
package AsyncFieldsExceedViaTirMsil

import Std.Task

async func pause(): Int {
  await Std.Task.delay(1);
  1
}

async func poll(limit: in Int, tag: in String): Result[String, String] {
  var attempt = 0
  while attempt < limit {
    val a = attempt + 1
    val b = a * 2
    val c = b + 1
    val got = await pause()
    val d = got + c
    match Some(value = d) {
      case Some(v) -> {
        val e = v + 1
        val f = e + 1
        val g = f + 1
        if g > 10 {
          return Ok(value = tag + toString(g))
        }
      }
      case None -> ()
    }
    attempt = attempt + 1
  }
  Err(error = tag + "none")
}

func main(): Int {
  val r = await poll(5, "t")
  match r {
    case Ok(value = s) -> println(s)
    case Err(error = e) -> println(e)
  }
  0
}

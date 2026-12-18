//! async_fields_exceed.l - an `async func` whose typed-IR state machine needs more fields than the AST pre-scan predicts (a loop keeps every
//! local and every pattern binding live across the suspension, as in `lyric-search`'s `msAwaitTask`): the bridge reruns the build with the
//! exact count as the prediction (D1490), so the function lowers from the typed IR with no fallback and no strict refusal.
package AsyncFieldsExceedViaTirMsil

import Std.Task

record Reply {
  code: Int
  body: String
}

func fetch(n: in Int): Result[Reply, String] {
  if n < 0 {
    Err(error = "bad")
  } else {
    Ok(value = Reply(code = n, body = "b" + toString(n)))
  }
}

async func read(r: in Reply): Result[Option[String], String] {
  await Std.Task.delay(1);
  if r.code > 100 {
    Err(error = "big")
  } else if r.code > 2 {
    Ok(value = Some(value = r.body))
  } else {
    Ok(value = None)
  }
}

async func poll(limit: in Int, tag: in String): Result[String, String] {
  val path = "/tasks/" + toString(limit)
  var attempt = 0
  while attempt < limit {
    val checked = fetch(attempt)
    match checked {
      case Err(e) -> return Err(error = e)
      case Ok(reply) -> {
        val parsed = await read(reply)
        match parsed {
          case Err(e2) -> return Err(error = e2)
          case Ok(doc) -> {
            defer {
              println("disposed")
            }
            var status: String = "enqueued"
            match doc {
              case Some(v) -> {
                status = v
              }
              case None -> ()
            }
            if status == "b3" {
              return Ok(value = tag + status)
            }
            if status == "failed" {
              var reason = path + " task " + toString(attempt) + " failed"
              match doc {
                case Some(w) -> match Some(value = w) {
                  case Some(x) -> {
                    reason = x
                  }
                  case None -> ()
                }
                case None -> ()
              }
              return Err(error = reason)
            }
          }
        }
      }
    }
    await Std.Task.delay(1)
    attempt = attempt + 1
  }
  Err(error = tag + "none")
}

func main(): Int {
  match await poll(6, "t") {
    case Ok(s) -> println(s)
    case Err(e) -> println(e)
  }
  0
}

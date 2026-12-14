//! async_match_nested.l - an async function whose `match` arm binds through a nested constructor, tuple or `@` pattern and then awaits lowers
//! from TIR: the Pass 1 field prediction counts the intermediate values the arm keeps across the suspension (docs/70 phase 4c part 23, D1416).
package AsyncMatchNestedViaTirMsil

async func pause(): Int {
  return 1
}

async func nestedPattern(o: in Option[(Int, String)]): String {
  match o {
    case Some((n, s)) -> {
      await pause()
      s + toString(n)
    }
    case None -> "none"
  }
}

async func atPattern(o: in Option[Int]): String {
  match o {
    case whole @ Some(v) -> {
      await pause()
      match whole {
        case Some(w) -> toString(v) + "/" + toString(w)
        case None -> "lost"
      }
    }
    case None -> "none"
  }
}

func main(): Int {
  println(await nestedPattern(Some((7, "a"))))
  println(await nestedPattern(None))
  println(await atPattern(Some(4)))
  0
}

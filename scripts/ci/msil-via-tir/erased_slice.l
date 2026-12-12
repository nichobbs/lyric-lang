package ErasedSliceFixture

import Std.Collections

record Entry {
  key: String
  value: String
}

func h(b: in slice[Byte], meta: in slice[Entry]): Result[slice[Byte], String] {
  Ok(b)
}

func run(f: in (slice[Byte], slice[Entry]) -> Result[slice[Byte], String], b: in slice[Byte], m: in slice[Entry]): Int {
  match f(b, m) {
    case Ok(r) -> r.length
    case Err(_) -> 0
  }
}

func main(): Int {
  val bs: slice[Byte] = [1u8, 2u8, 3u8]
  val es: slice[Entry] = [Entry(key = "a", value = "b")]
  println(toString(run(h, bs, es)))
  0
}

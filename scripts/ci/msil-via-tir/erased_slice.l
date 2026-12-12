package ErasedSliceFixture

import Std.Collections

record Entry {
  key: String
  value: String
}

union Tag {
  case Plain
  case Named(name: String)
}

func h(b: in slice[Byte], meta: in slice[Entry]): Result[slice[Byte], String] {
  Ok(b)
}

func make(n: in Int): slice[Entry] {
  [Entry(key = "k", value = toString(n))]
}

func tags(n: in Int): slice[Tag] {
  [Plain, Named(name = toString(n))]
}

func run(f: in (slice[Byte], slice[Entry]) -> Result[slice[Byte], String], b: in slice[Byte], m: in slice[Entry]): Int {
  match f(b, m) {
    case Ok(r) -> r.length
    case Err(_) -> 0
  }
}

func fromFn(g: in (Int) -> slice[Entry]): Int {
  val es = g(7)
  es.length
}

func fromTagFn(g: in (Int) -> slice[Tag]): Int {
  val ts = g(3)
  ts.length
}

func main(): Int {
  val bs: slice[Byte] = [1u8, 2u8, 3u8]
  val es: slice[Entry] = [Entry(key = "a", value = "b")]
  println(toString(run(h, bs, es)))
  println(toString(fromFn(make)))
  println(toString(fromTagFn(tags)))
  0
}

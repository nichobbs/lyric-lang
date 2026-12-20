package MainArgsFixture

import Std.Core

func main(args: in slice[String]): Int {
  println(toString(args.length))
  0
}

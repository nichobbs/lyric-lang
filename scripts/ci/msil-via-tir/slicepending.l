//! slicepending.l - the slice builtins `append`, `concat` and `slice` with operands already on the evaluation stack, lowered from TIR
//! on dotnet (docs/70 phase 4c, D1150): the copy is one `Array.Copy` call, so no backward branch needs an empty stack.
package SlicePendingViaTirMsil

import Std.Core

func viaSlice(xs: in slice[Int]): Int {
  xs.length * 100 + xs.slice(1, 3).length * 10 + xs.slice(0, 2)[1]
}

func viaAppend(xs: in slice[Int]): Int {
  1000 + xs.append(4).length + xs.append(9)[3]
}

func viaConcat(xs: in slice[Int], ys: in slice[Int]): Int {
  7 + xs.concat(ys).length * 2 + xs.concat(ys)[4]
}

func main(): Int {
  val xs: slice[Int] = [5, 6, 7]
  val ys: slice[Int] = [8, 9]
  println(viaSlice(xs))
  println(viaAppend(xs))
  println(viaConcat(xs, ys))
  return 0
}

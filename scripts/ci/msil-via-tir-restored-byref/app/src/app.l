package ByrefApp

import Std.Core
import ByrefLib

func main(): Int {
  var bi = Box(v = 1)
  bi.set(40)
  var ti = 0
  bi.fetch(ti)
  var oi = 0
  bi.fetchOut(oi)
  var xi = 0
  bi.take(xi)
  var yi = 0
  Box.takeOut(bi, yi)
  println(toString(bi.v) + " " + toString(ti) + " " + toString(oi) + " " + toString(xi) + " " + toString(yi))

  var bs = Box(v = "a")
  bs.set("z")
  var ts = ""
  bs.fetch(ts)
  var os = ""
  bs.fetchOut(os)
  var xs = ""
  bs.take(xs)
  var ys = ""
  Box.takeOut(bs, ys)
  println(bs.v + " " + ts + " " + os + " " + xs + " " + ys)
  0
}

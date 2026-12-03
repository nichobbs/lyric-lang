//! A generic function whose contract another package must see enforced.
package Gc.Lib

import Std.Core
import Std.Collections

pub func firstPositive[T](n: in Int, x: in T): T
  requires: n > 0
{
  x
}

pub func padded[T](n: in Int, x: in T): T
  ensures: n > 0
{
  x
}

pub func atIndex[T](xs: in List[T], i: in Int): T
  requires: i >= 0 and i < xs.count
{
  xs[i]
}

pub func echoed[T](x: in T, ok: in Bool): T
  ensures: ok
{
  x
}

pub func keep[T](n: in Int, x: in T): T
  requires: n > 0
  = x

pub func bumped[T](n: in Int, x: in T): Int
  ensures: result == old(n) + 1
{
  n + 1
}

pub func stalled[T](n: in Int, x: in T): Int
  ensures: result == old(n) + 1
{
  n
}

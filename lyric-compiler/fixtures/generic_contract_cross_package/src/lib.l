//! A generic function whose contract another package must see enforced.
package Gc.Lib

import Std.Core
import Std.Collections
import Std.Buffer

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

pub func sized[T](n: in Int, x: in T): buffer[T]
  where T: Plain
  requires: n >= 0
  ensures: result.length == n
{
  filled(n, x)
}

pub func missized[T](n: in Int, x: in T): buffer[T]
  where T: Plain
  ensures: result.length == n + 1
{
  filled(n, x)
}

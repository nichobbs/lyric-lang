//! Generic functions returning a buffer, in a package that imports neither Std.Collections nor anything else
//! that names `List`: a consumer's check of the specialisation must lower the buffer operations of the
//! contract assertions without it (#9571).
package Gc.BufLib

import Std.Core
import Std.Buffer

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

//! std/source_loc.l - a position in Lyric source.
//!
//! An aspect's `call.caller` (docs/26 §4.3) is an `Option[SourceLoc]`: the
//! position of the call that entered the woven function.
package Std.SourceLoc

import Std.Core

/// A position in a source file: the file's name without its directory, so a
/// build does not depend on where it ran, and a 1-based line and column.
pub record SourceLoc {
  file: String
  line: Int
  column: Int
}

/// `None` when `line` is not a position (a call with no known caller).
pub func callerLocation(file: in String, line: in Int, column: in Int): Option[SourceLoc] {
  if line > 0 {
    Some(value = SourceLoc(file = file, line = line, column = column))
  } else {
    None
  }
}

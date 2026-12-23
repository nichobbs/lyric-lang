//! Printed aspect, wire and config templates of a package interface (D1563).
//!
//! A library's `pub aspect`, `pub wire` and `pub config` templates are woven or expanded in the consuming package before it is
//! checked, so they cannot travel as typed IR.  The producer prints the declaration with the formatter's AST printer
//! (`Lyric.Fmt.itemDoc`) and reads it back; the consumer parses the same text.
package Lyric.IfaceTemplate

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Fmt
import Std.String as Str

/// The package name a printed template is wrapped in to parse it: templates are declarations, not files.
pub func templatePackage(): String {
  "Lyric.TemplateSource"
}

/// `item` printed as source text.  Comments are not carried, so the text depends only on the declaration.
pub func printItem(item: in Item): String {
  var ctx = Fmt.newFmtCtx(newList())
  val lines = Fmt.itemDoc(item, ctx)
  var text = ""
  for line in lines {
    text = text + line + "\n"
  }
  text
}

/// The declaration in `source`, a text `printItem` wrote.  None when it does not parse as exactly one declaration.
pub func parseTemplate(source: in String): Option[Item] {
  val parsed = parse("package " + templatePackage() + "\n\n" + source)
  for d in parsed.diagnostics {
    match d.severity {
      case DiagError -> return None
      case DiagWarning -> ()
    }
  }
  if parsed.file.items.count == 1 {
    Some(value = parsed.file.items[0])
  } else {
    None
  }
}

/// `item` printed, when the printed text reads back as a declaration that prints the same; Err with the text otherwise, which the
/// producer reports as I0016 rather than shipping a template a consumer would read differently.
pub func templateSource(item: in Item): Result[String, String] {
  val source = printItem(item)
  match parseTemplate(source) {
    case Some(again) -> if printItem(again) == source { Ok(value = source) } else { Err(error = source) }
    case None -> Err(error = source)
  }
}

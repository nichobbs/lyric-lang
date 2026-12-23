//! Printed templates of a package interface (D1563): the declarations a library exports for weaving and expansion read back as
//! they were printed.
@test_module
package Lyric.IfaceTemplateSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.IfaceTemplate

func itemsOf(src: in String): List[Item] {
  val parsed = parse(src)
  assertEqualInt(parsed.diagnostics.count, 0, "the input parses")
  parsed.file.items
}

func roundTrips(src: in String, label: in String) {
  val items = itemsOf("package L\n\n" + src)
  assertEqualInt(items.count, 1, label + ": one declaration")
  match templateSource(items[0]) {
    case Ok(source) -> match parseTemplate(source) {
      case Some(again) -> assertEqual(printItem(again), source, label + ": the text is stable")
      case None -> assertTrue(false, label + ": does not parse:\n" + source)
    }
    case Err(source) -> assertTrue(false, label + ": does not round-trip:\n" + source)
  }
}

test "an aspect with config, a row constraint, clauses and an around body round-trips" {
  roundTrips(
    "@inline_template\npub aspect Noisy {\n  config {\n    enabled: Bool = true\n    level: Int range 0 ..= 5 = 1\n  }\n  around(call) -> ret {\n    if config.enabled {\n      println(\"before \" + call.shortName)\n    }\n    ret = call.proceed()\n  }\n}\n",
    "C-mode"
  )
  roundTrips(
    "pub aspect Checked {\n  around(call) -> ret where TArgs has { userId: String } {\n    ret = call.proceed()\n  }\n}\n",
    "row clause"
  )
}

test "a wire template and a config template round-trip" {
  roundTrips("pub config Srv {\n  port: Int range 1 ..= 65535 = 8080\n}\n", "config")
  roundTrips(
    "pub wire Web {\n  @provided\n  settings: Settings\n  singleton server: Server = makeServer(settings)\n  expose server\n}\n",
    "wire"
  )
}

test "text that is not one declaration is refused" {
  assertFalse(isSome(parseTemplate("pub aspect {")), "a parse error")
  assertFalse(isSome(parseTemplate("pub val a: Int = 1\npub val b: Int = 2\n")), "two declarations")
}

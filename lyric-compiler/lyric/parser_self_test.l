//! parser_self_test.l — exercises the self-hosted Lyric.Parser library.
//! Run in CI via native `lyric test` (no F# runner shim).
@test_module
package Lyric.ParserSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.Lexer
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// Helpers.
// ─────────────────────────────────────────────────────────────────────────────
func diagCount(pr: in ParseResult): Int {
  pr.diagnostics.count
}

func itemCount(pr: in ParseResult): Int {
  pr.file.items.count
}

func importCount(pr: in ParseResult): Int {
  pr.file.imports.count
}

func firstItemKindName(pr: in ParseResult): String {
  if pr.file.items.count == 0 {
    return "<none>"
  }
  match pr.file.items[0].kind {
    case IConst(_) -> "const"
    case IVal(_) -> "val"
    case IFunc(_) -> "func"
    case ITypeAlias(_) -> "alias"
    case IDistinctType(_) -> "distinct"
    case IRecord(_) -> "record"
    case IExposedRec(_) -> "exposed_rec"
    case IUnion(_) -> "union"
    case IEnum(_) -> "enum"
    case IOpaque(_) -> "opaque"
    case IProtected(_) -> "protected"
    case IInterface(_) -> "interface"
    case IImpl(_) -> "impl"
    case IWire(_) -> "wire"
    case IScopeKind(_) -> "scope_kind"
    case IExtern(_) -> "extern"
    case IExternType(_) -> "extern_type"
    case IExternFunc(_) -> "extern_func"
    case ITest(_) -> "test"
    case IProperty(_) -> "property"
    case IFixture(_) -> "fixture"
    case IConfig(_) -> "config"
    case IAspect(_) -> "aspect"
    case IError -> "error"
  }
}

// Number of statements in the first item's function-body block (-1/-2/-3/-4
// for the various "not a block-bodied function" shapes).  Used to assert that a
// brace-`if` statement does not glue a following operator into one binop (#1943).
func firstFuncBodyStmtCount(pr: in ParseResult): Int {
  if pr.file.items.count == 0 {
    return -1
  }
  match pr.file.items[0].kind {
    case IFunc(fd) -> match fd.body {
      case Some(b) -> match b { case FBBlock(blk) -> blk.statements.count; case FBExpr(_) -> -2 }
      case None -> -3
    }
    case _ -> -4
  }
}

func packageName(pr: in ParseResult): String {
  val segs = pr.file.packageDecl.path.segments
  if segs.count == 0 {
    return ""
  }
  var s = segs[0]
  var i = 1
  while i < segs.count {
    s = s + "." + segs[i]
    i = i + 1
  }
  s
}

// The alias captured for the first item of the first import's selector
// group (or the single-item selector's own alias), or a sentinel string
// when there is no import / no selector / no alias to check.
func firstImportItemAlias(pr: in ParseResult): String {
  if pr.file.imports.count == 0 {
    return "<no-import>"
  }
  match pr.file.imports[0].selector {
    case None -> "<no-selector>"
    case Some(sel) -> {
      match sel {
        case ISSingle(item) -> match item.asAlias { case Some(a) -> a; case None -> "<no-alias>" }
        case ISGroup(items) -> {
          if items.count == 0 {
            "<empty-group>"
          } else {
            match items[0].asAlias {
              case Some(a) -> a
              case None -> "<no-alias>"
            }
          }
        }
      }
    }
  }
}

// Number of items in the first import's selector group (1 for a
// single-item selector, 0 for no selector at all, -1 when there is no
// import to check).
func firstImportSelectorItemCount(pr: in ParseResult): Int {
  if pr.file.imports.count == 0 {
    return -1
  }
  match pr.file.imports[0].selector {
    case None -> 0
    case Some(sel) -> match sel { case ISSingle(_) -> 1; case ISGroup(items) -> items.count }
  }
}

// The `name` field of the `n`th item in the first import's selector group.
func nthImportSelectorItemName(pr: in ParseResult, n: in Int): String {
  if pr.file.imports.count == 0 {
    return "<no-import>"
  }
  match pr.file.imports[0].selector {
    case None -> "<no-selector>"
    case Some(sel) -> {
      match sel {
        case ISSingle(item) -> if n == 0 { item.name } else { "<out-of-range>" }
        case ISGroup(items) -> if n >= 0 and n < items.count { items[n].name } else { "<out-of-range>" }
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "empty source" {
  val pr = parse("")
  assertEqualInt(diagCount(pr), 0, "empty: no diagnostics")
  assertEqualInt(itemCount(pr), 0, "empty: no items")
}

// Spans index the lexer's normalised text, so `source` is that text: slicing
// it by a span gives the item's own text in a CRLF file too.
test "source is the line-ending-normalised text the spans index" {
  val pr = parse("package P\r\n\r\nfunc f(): Int {\r\n  1\r\n}\r\nfunc g(): Int {\r\n  2\r\n}\r\n")
  assertEqualInt(diagCount(pr), 0, "crlf: no diagnostics")
  assertEqual(pr.source, "package P\n\nfunc f(): Int {\n  1\n}\nfunc g(): Int {\n  2\n}\n", "crlf: normalised")
  val sp = pr.file.items[1].span
  assertEqual(
    pr.source.substring(sp.startPos.offset, sp.endPos.offset - sp.startPos.offset),
    "func g(): Int {\n  2\n}",
    "crlf: the second item's span slices its text"
  )
}

test "package decl" {
  val pr = parse("package Foo.Bar\n")
  assertEqualInt(diagCount(pr), 0, "package: no diagnostics")
  assertEqual(packageName(pr), "Foo.Bar", "package: name")
}

test "import" {
  val pr = parse("package P\nimport Std.Core\n")
  assertEqualInt(diagCount(pr), 0, "import: no diagnostics")
  assertEqualInt(importCount(pr), 1, "import: one import")
  assertFalse(pr.file.imports[0].isExtern, "import: isExtern is false for regular import")
}

test "import extern" {
  val pr = parse("package P\nimport extern System.Net.Http.{ HttpClient }\n")
  assertEqualInt(diagCount(pr), 0, "import extern: no diagnostics")
  assertEqualInt(importCount(pr), 1, "import extern: one import")
  assertTrue(pr.file.imports[0].isExtern, "import extern: isExtern flag is true")
}

test "import extern with alias" {
  val pr = parse("package P\nimport extern Docker.DotNet.{ DockerClient as HostClient }\n")
  assertEqualInt(diagCount(pr), 0, "import extern alias: no diagnostics")
  assertEqualInt(importCount(pr), 1, "import extern alias: one import")
  assertTrue(pr.file.imports[0].isExtern, "import extern alias: isExtern flag is true")
  assertEqual(firstImportItemAlias(pr), "HostClient", "import extern alias: selector item alias is captured")
}

test "import extern with multiple items in selector group" {
  val pr = parse("package P\nimport extern System.Net.Http.{ HttpClient, HttpRequestMessage, HttpResponseMessage }\n")
  assertEqualInt(diagCount(pr), 0, "import extern multi: no diagnostics")
  assertEqualInt(importCount(pr), 1, "import extern multi: one import declaration")
  assertTrue(pr.file.imports[0].isExtern, "import extern multi: isExtern flag is true")
  assertEqualInt(firstImportSelectorItemCount(pr), 3, "import extern multi: three selector items")
  assertEqual(nthImportSelectorItemName(pr, 0), "HttpClient", "import extern multi: first item name")
  assertEqual(nthImportSelectorItemName(pr, 1), "HttpRequestMessage", "import extern multi: second item name")
  assertEqual(nthImportSelectorItemName(pr, 2), "HttpResponseMessage", "import extern multi: third item name")
}

test "pub use extern" {
  val pr = parse("package P\npub use extern System.Net.Http.{ HttpClient }\n")
  assertEqualInt(diagCount(pr), 0, "pub use extern: no diagnostics")
  assertEqualInt(importCount(pr), 1, "pub use extern: one import")
  assertTrue(pr.file.imports[0].isExtern, "pub use extern: isExtern flag is true")
}

test "import extern without selector" {
  val pr = parse("package P\nimport extern System.Net.Http.HttpClient\n")
  assertEqualInt(diagCount(pr), 0, "import extern without selector: no diagnostics")
  assertEqualInt(importCount(pr), 1, "import extern without selector: one import")
  assertTrue(pr.file.imports[0].isExtern, "import extern without selector: isExtern flag is true")
}

test "pub use extern without selector" {
  // Mirrors "import extern without selector": grammar.ebnf §2.1 documents
  // that a bare selector-less extern import is valid for both the
  // `import extern` and `pub use extern` forms (D116 Q47-001, docs/01 §9.2),
  // binding the single external type named by the trailing path segment.
  val pr = parse("package P\npub use extern Docker.DotNet.DockerClient\n")
  assertEqualInt(diagCount(pr), 0, "pub use extern without selector: no diagnostics")
  assertEqualInt(importCount(pr), 1, "pub use extern without selector: one import")
  assertTrue(pr.file.imports[0].isExtern, "pub use extern without selector: isExtern flag is true")
  assertTrue(pr.file.imports[0].isPubUse, "pub use extern without selector: isPubUse flag is true")
}

test "func decl" {
  val pr = parse("package P\nfunc add(x: in Int, y: in Int): Int { x + y }\n")
  assertEqualInt(diagCount(pr), 0, "func: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "func: one item")
  assertEqual(firstItemKindName(pr), "func", "func: kind is func")
}

// #1943: a brace-terminated `if` in statement position is a complete statement,
// not the left operand of a following binary operator.  `if n > 10 { return
// 100 }` then a bare `-1` on the next line must parse as TWO statements (the
// if-statement and the `-1` fall-through value), not one glued `(if …) - 1`.
test "if stmt does not glue operator" {
  val pr = parse("package P\nfunc f(n: in Int): Int {\n  if n > 10 { return 100 }\n  -1\n}\n")
  assertEqualInt(diagCount(pr), 0, "if-stmt-sei: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "if-stmt-sei: two statements, not a glued binop")
}

// The same for `match` in statement position.
test "match stmt does not glue operator" {
  val pr = parse("package P\nfunc f(n: in Int): Int {\n  match n { case _ -> { return 1 } }\n  -1\n}\n")
  assertEqualInt(diagCount(pr), 0, "match-stmt-sei: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "match-stmt-sei: two statements, not a glued binop")
}

// Same-line operator after brace-if in statement position: the operator is on
// the SAME line as the closing `}` — it still parses as two separate statements
// (the if-statement and then the operator-expression), not as a glued binop.
test "if stmt same-line operator does not glue" {
  val pr = parse("package P\nfunc f(n: in Int): Int {\n  if n > 10 { return 100 } -1\n}\n")
  assertEqualInt(diagCount(pr), 0, "if-stmt-same-line: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "if-stmt-same-line: two statements, not a glued binop")
}

// Value position is unaffected: an `if` after `=` is an ordinary operand, so the
// initialiser is a single expression (one `val` statement).
test "value if still single expr" {
  val pr = parse("package P\nfunc f(c: in Bool): Int {\n  val x = if c { 1 } else { 2 }\n  x\n}\n")
  assertEqualInt(diagCount(pr), 0, "value-if: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "value-if: val-stmt + trailing x")
}

test "record decl" {
  val pr = parse("package P\nrecord Point { x: Int; y: Int }\n")
  assertEqualInt(diagCount(pr), 0, "record: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "record: one item")
  assertEqual(firstItemKindName(pr), "record", "record: kind is record")
}

// Returns the `isMutable` flag of the first field of the first record in the
// parsed file, or panics if the shape is not a record-with-a-field.  Used by
// the `var`-field regression tests below.
func firstRecordFieldIsMutable(pr: in ParseResult): Bool {
  if pr.file.items.count == 0 {
    panic("no items")
  }
  match pr.file.items[0].kind {
    case IRecord(decl) -> {
      if decl.members.count == 0 {
        panic("record has no members")
      }
      match decl.members[0] {
        case RMField(f) -> f.isMutable
        case _ -> panic("first member is not a field")
      }
    }
    case _ -> panic("first item is not a record")
  }
}

// `var`-prefixed mutable record fields (language reference §3.4) must
// parse without diagnostics.
test "mutable record field" {
  val pr = parse("package P\nrecord Counter {\n  var count: Int\n  step: Int\n}\n")
  assertEqualInt(diagCount(pr), 0, "var-field: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "var-field: one item")
  assertEqual(firstItemKindName(pr), "record", "var-field: kind is record")
  assertTrue(firstRecordFieldIsMutable(pr), "var-field: first field is mutable")
}

test "immutable record field" {
  val pr = parse("package P\nrecord Point { x: Int; y: Int }\n")
  assertEqualInt(diagCount(pr), 0, "plain-field: no diagnostics")
  assertTrue(not firstRecordFieldIsMutable(pr), "plain-field: first field is immutable")
}

// `pub var` ordering: visibility precedes the `var` marker.
test "pub mutable record field" {
  val pr = parse("package P\nrecord Box {\n  pub var value: String\n}\n")
  assertEqualInt(diagCount(pr), 0, "pub-var-field: no diagnostics")
  assertTrue(firstRecordFieldIsMutable(pr), "pub-var-field: field is mutable")
}

test "union decl" {
  val pr = parse("package P\nunion Color { case Red; case Green; case Blue }\n")
  assertEqualInt(diagCount(pr), 0, "union: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "union: one item")
  assertEqual(firstItemKindName(pr), "union", "union: kind is union")
}

test "distinct type decl" {
  val pr = parse("package P\ntype Age = Int range 0 ..= 150\n")
  assertEqualInt(diagCount(pr), 0, "distinct: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "distinct: one item")
  assertEqual(firstItemKindName(pr), "distinct", "distinct: kind")
}

test "type alias decl" {
  val pr = parse("package P\nalias Name = String\n")
  assertEqualInt(diagCount(pr), 0, "alias: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "alias: one item")
  assertEqual(firstItemKindName(pr), "alias", "alias: kind")
}

test "val decl" {
  val pr = parse("package P\nval pi: Double = 3.14159\n")
  assertEqualInt(diagCount(pr), 0, "val: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "val: one item")
  assertEqual(firstItemKindName(pr), "val", "val: kind")
}

test "multiple items" {
  val src = "package P\nrecord A { x: Int }\nrecord B { y: String }\nfunc f(): Unit { }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "multi: no diagnostics")
  assertEqualInt(itemCount(pr), 3, "multi: three items")
}

test "func with contracts" {
  val src = "package P\nfunc divide(x: in Int, y: in Int): Int\n  requires: y != 0\n  ensures: result * y == x\n  { x / y }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "contracts: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "contracts: one item")
  assertEqual(firstItemKindName(pr), "func", "contracts: kind is func")
}

test "enum decl" {
  val pr = parse("package P\nenum Dir { case North; case South; case East; case West }\n")
  assertEqualInt(diagCount(pr), 0, "enum: no diagnostics")
  assertEqual(firstItemKindName(pr), "enum", "enum: kind")
}

test "interface decl" {
  val src = "package P\ninterface Printable { func print(self: in Self): Unit }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "interface: no diagnostics")
  assertEqual(firstItemKindName(pr), "interface", "interface: kind")
}

test "pub visibility" {
  val pr = parse("package P\npub func foo(): Unit { }\n")
  assertEqualInt(diagCount(pr), 0, "pub: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "pub: one item")
  val item = pr.file.items[0]
  match item.visibility {
    case Some(_) -> {
    }
    case None -> {
      assertTrue(false, "pub: visibility should be Some")
    }
  }
}

test "annotation" {
  val pr = parse("package P\n@pure\npub func foo(): Unit { }\n")
  assertEqualInt(diagCount(pr), 0, "ann: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "ann: one item")
}

test "match expr" {
  val src = "package P\nfunc f(x: in Int): String {\n  match x {\n    case 0 -> \"zero\"\n    case _ -> \"other\"\n  }\n}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "match: no diagnostics")
  assertEqual(firstItemKindName(pr), "func", "match: kind")
}

test "if expr" {
  val src = "package P\nfunc abs(x: in Int): Int { if x < 0 { -x } else { x } }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "if: no diagnostics")
}

test "generic func" {
  val src = "package P\nfunc identity[T](x: in T): T { x }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "generic: no diagnostics")
  assertEqual(firstItemKindName(pr), "func", "generic: kind")
}

// ── D046 config block parser (self-host mirror of F# bootstrap) ──
test "config block" {
  val src = "package P\nconfig Settings { port: Int = 8080 }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "config: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "config: one item")
  assertEqual(firstItemKindName(pr), "config", "config: kind")
}

test "config block multiple fields" {
  val src = "package P\nconfig Settings { port: Int = 8080; host: String = \"0.0.0.0\"; secret: String }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "config-multi: no diagnostics")
  match pr.file.items[0].kind {
    case IConfig(cd) -> {
      assertEqual(cd.name, "Settings", "config-multi: name")
      assertEqualInt(cd.fields.count, 3, "config-multi: three fields")
    }
    case _ -> assertTrue(false, "config-multi: expected IConfig")
  }
}

test "config as param name" {
  // `config` must remain usable as a parameter name; the dispatch is
  // context-sensitive (only fires when followed by an identifier in
  // module scope, not inside a function signature).
  val src = "package P\nfunc describe(config: in String): String { config }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "config-as-param: no diagnostics")
  assertEqual(firstItemKindName(pr), "func", "config-as-param: kind is func")
}

// ── D047 aspect block parser (self-host mirror of F# bootstrap) ──
test "aspect block" {
  val src = "package P\naspect Logging {\n" + "  matches: name like \"handle*\"\n" +
    "  around(args) -> ret { proceed(args) }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "aspect: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "aspect: one item")
  assertEqual(firstItemKindName(pr), "aspect", "aspect: kind")
  match pr.file.items[0].kind {
    case IAspect(ad) -> {
      assertEqual(ad.name, "Logging", "aspect: name")
      assertEqualInt(ad.matches.count, 1, "aspect: one matcher")
      match ad.around {
        case Some(_) -> {
        }
        case None -> assertTrue(false, "aspect: around present")
      }
    }
    case _ -> assertTrue(false, "aspect: expected IAspect")
  }
}

// `matches: name in { fn1, fn2 }` — set-membership matcher (#2450).
test "aspect matches name in" {
  val src = "package P\naspect Auth from X.Y {\n" + "  matches: name in { foo, bar, baz }\n" + "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "aspect name-in: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "aspect name-in: one item")
  match pr.file.items[0].kind {
    case IAspect(ad) -> {
      assertEqualInt(ad.matches.count, 1, "aspect name-in: one matcher")
      match ad.matches[0] {
        case AMNameIn(names, _) -> {
          assertEqualInt(names.count, 3, "aspect name-in: three names")
          assertEqual(names[0], "foo", "aspect name-in: first name")
          assertEqual(names[2], "baz", "aspect name-in: third name")
        }
        case _ -> assertTrue(false, "aspect name-in: expected AMNameIn matcher")
      }
    }
    case _ -> assertTrue(false, "aspect name-in: expected IAspect")
  }
}

// P0321 — missing `{` after `name in`.
test "aspect name-in missing brace P0321" {
  val pr = parse("package P\naspect A from X {\n  matches: name in foo, bar\n}\n")
  assertTrue(hasDiagCode(pr, "P0321"), "P0321: missing '{' after 'name in'")
}

// P0322 — missing `}` to close `name in { ... }` (EOF before the close).
test "aspect name-in missing close brace P0322" {
  val pr = parse("package P\naspect A from X {\n  matches: name in { foo, bar")
  assertTrue(hasDiagCode(pr, "P0322"), "P0322: missing '}' to close 'name in { ... }'")
}

test "aspect as param name" {
  val src = "package P\nfunc tag(aspect: in String): String { aspect }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "aspect-as-param: no diagnostics")
  assertEqual(firstItemKindName(pr), "func", "aspect-as-param: kind is func")
}

// docs/56 / D115 — `where TArgs has { field: Type, ... }` row constraint on
// B'-mode `around` advice. `TArgs` and `has` are contextual (recognised only
// in this position), not reserved words.
test "aspect around args row clause" {
  val src = "package P\naspect ValidateKey from X.Y {\n" +
    "  around(call) -> ret where TArgs has { apiKey: String, retries: Int } {\n" +
    "    ret = call.proceed()\n" +
    "  }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "args-row: no diagnostics")
  match pr.file.items[0].kind {
    case IAspect(ad) -> {
      match ad.around {
        case Some(a) -> {
          match a.argsRow {
            case Some(fields) -> {
              assertEqualInt(fields.count, 2, "args-row: two fields")
              assertEqual(fields[0].name, "apiKey", "args-row: first field name")
              assertEqual(testTypeExprName(fields[0].ty), "String", "args-row: first field type")
              assertEqual(fields[1].name, "retries", "args-row: second field name")
              assertEqual(testTypeExprName(fields[1].ty), "Int", "args-row: second field type")
            }
            case None -> assertTrue(false, "args-row: expected Some(fields)")
          }
        }
        case None -> assertTrue(false, "args-row: expected around present")
      }
    }
    case _ -> assertTrue(false, "args-row: expected IAspect")
  }
}

test "aspect around no args row clause defaults to None" {
  val src = "package P\naspect Logging from X.Y {\n" + "  around(call) -> ret { ret = call.proceed() }\n" + "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "no-args-row: no diagnostics")
  match pr.file.items[0].kind {
    case IAspect(ad) -> {
      match ad.around {
        case Some(a) -> {
          match a.argsRow {
            case None -> {
            }
            case Some(_) -> assertTrue(false, "no-args-row: expected None")
          }
        }
        case None -> assertTrue(false, "no-args-row: expected around present")
      }
    }
    case _ -> assertTrue(false, "no-args-row: expected IAspect")
  }
}

// P0326 — the where-bound name in around-advice position must be `TArgs`.
test "aspect args row clause wrong name P0326" {
  val pr = parse(
    "package P\naspect A from X.Y {\n" +
      "  around(call) -> ret where Foo has { apiKey: String } { ret = call.proceed() }\n" +
      "}\n"
  )
  assertTrue(hasDiagCode(pr, "P0326"), "P0326: where-bound name must be 'TArgs'")
}

// P0327 — `has` must follow `where TArgs`.
test "aspect args row clause missing has P0327" {
  val pr = parse(
    "package P\naspect A from X.Y {\n" +
      "  around(call) -> ret where TArgs { apiKey: String } { ret = call.proceed() }\n" +
      "}\n"
  )
  assertTrue(hasDiagCode(pr, "P0327"), "P0327: expected 'has' after 'where TArgs'")
}

// Missing identifier after `where` must emit P0325 alone, not also a
// misleading P0326 ("expected 'TArgs'") against the synthesised error name.
test "aspect args row clause missing identifier emits only P0325" {
  val pr = parse(
    "package P\naspect A from X.Y {\n" +
      "  around(call) -> ret where { apiKey: String } { ret = call.proceed() }\n" +
      "}\n"
  )
  assertTrue(hasDiagCode(pr, "P0325"), "P0325: expected 'TArgs' after 'where'")
  assertTrue(not hasDiagCode(pr, "P0326"), "P0326 must not also fire on a missing identifier")
}

// P0330 — a row clause must declare at least one field.
test "aspect args row clause empty emits P0330" {
  val pr = parse(
    "package P\naspect A from X.Y {\n" + "  around(call) -> ret where TArgs has { } { ret = call.proceed() }\n" +
      "}\n"
  )
  assertTrue(hasDiagCode(pr, "P0330"), "P0330: args row constraint must declare at least one field")
}

// A missing `}` (P0329) must not also trigger a misleading P0330 — the
// clause is malformed, not merely empty, and P0329 alone names the problem.
test "aspect args row clause missing close brace emits only P0329" {
  val pr = parse("package P\naspect A from X.Y {\n  around(call) -> ret where TArgs has {")
  assertTrue(hasDiagCode(pr, "P0329"), "P0329: expected '}' to close args row constraint")
  assertTrue(not hasDiagCode(pr, "P0330"), "P0330 must not also fire when '}' is missing")
}

// #4619 — a row clause on its own line (after the stmt-end the lexer inserts
// following `ret`) must still be recognised, not silently dropped.
test "aspect args row clause on its own line still parses" {
  val src = "package P\naspect ValidateKey from X.Y {\n" + "  around(call) -> ret\n" +
    "  where TArgs has { apiKey: String } {\n" +
    "    ret = call.proceed()\n" +
    "  }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "args-row-newline: no diagnostics")
  match pr.file.items[0].kind {
    case IAspect(ad) -> {
      match ad.around {
        case Some(a) -> {
          match a.argsRow {
            case Some(fields) -> assertEqualInt(
              fields.count,
              1,
              "args-row-newline: row clause recognised across the line break"
            )
            case None -> assertTrue(false, "args-row-newline: expected Some(fields), clause was dropped")
          }
        }
        case None -> assertTrue(false, "args-row-newline: expected around present")
      }
    }
    case _ -> assertTrue(false, "args-row-newline: expected IAspect")
  }
}

// P0331 — a row clause must not declare the same field name twice (#4620).
test "aspect args row clause duplicate field emits P0331" {
  val pr = parse(
    "package P\naspect A from X.Y {\n" +
      "  around(call) -> ret where TArgs has { apiKey: String, apiKey: Int } { ret = call.proceed() }\n" +
      "}\n"
  )
  assertTrue(hasDiagCode(pr, "P0331"), "P0331: duplicate field in args row constraint")
}

func diagMessageOf(pr: in ParseResult, code: in String): String {
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == code {
      return pr.diagnostics[i].message
    }
    i = i + 1
  }
  ""
}

func hasDiagCode(pr: in ParseResult, code: in String): Bool {
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == code {
      return true
    }
    i = i + 1
  }
  false
}

// D093: the pure position-introducer hard keywords (entry, type, record,
// union, enum, interface, wire, fixture, property, test, alias) are usable
// as ordinary identifiers — binding names (`val`/`var`/`let`), parameter
// names, and value references — because they only carry keyword meaning at
// item position (or, for `entry`, inside a protected-type body).
test "contextual keywords as identifiers" {
  val valEntry = parse("package P\nfunc f(): Int {\n  val entry = 5\n  return entry\n}\n")
  assertEqualInt(diagCount(valEntry), 0, "ctx-kw: `val entry` + `return entry` parses clean")
  val varType = parse("package P\nfunc f(): Int {\n  var type = 5\n  return type\n}\n")
  assertEqualInt(diagCount(varType), 0, "ctx-kw: `var type` parses clean")
  val param = parse("package P\nfunc f(record: in Int, test: in Int): Int { record + test }\n")
  assertEqualInt(diagCount(param), 0, "ctx-kw: `record`/`test` parameter names parse clean")
  val memberRef = parse("package P\nfunc f(union: in Int): Int { union }\n")
  assertEqualInt(diagCount(memberRef), 0, "ctx-kw: `union` value reference parses clean")
  // Remaining six contextual keywords not covered by the above cases.
  val alias = parse("package P\nfunc f(): Int {\n  val alias = 1\n  alias\n}\n")
  assertEqualInt(diagCount(alias), 0, "ctx-kw: `alias` as binding name parses clean")
  val enum = parse("package P\nfunc f(): Int {\n  val enum = 2\n  enum\n}\n")
  assertEqualInt(diagCount(enum), 0, "ctx-kw: `enum` as binding name parses clean")
  val interface = parse("package P\nfunc f(): Int {\n  val interface = 3\n  interface\n}\n")
  assertEqualInt(diagCount(interface), 0, "ctx-kw: `interface` as binding name parses clean")
  val wire = parse("package P\nfunc f(): Int {\n  val wire = 4\n  wire\n}\n")
  assertEqualInt(diagCount(wire), 0, "ctx-kw: `wire` as binding name parses clean")
  val fixture = parse("package P\nfunc f(): Int {\n  val fixture = 5\n  fixture\n}\n")
  assertEqualInt(diagCount(fixture), 0, "ctx-kw: `fixture` as binding name parses clean")
  val property = parse("package P\nfunc f(): Int {\n  val property = 6\n  property\n}\n")
  assertEqualInt(diagCount(property), 0, "ctx-kw: `property` as binding name parses clean")
}

// The same keywords keep their keyword meaning at item position.
test "contextual keywords still keywords" {
  val distinct = parse("package P\ntype Age = Int\n")
  assertEqualInt(diagCount(distinct), 0, "ctx-kw: `type X = …` still a distinct type")
  assertEqual(firstItemKindName(distinct), "distinct", "ctx-kw: `type` item kind preserved")
  val rec = parse("package P\nrecord Point {\n  x: Int\n  y: Int\n}\n")
  assertEqualInt(diagCount(rec), 0, "ctx-kw: `record R { … }` still a record")
  assertEqual(firstItemKindName(rec), "record", "ctx-kw: `record` item kind preserved")
}

// A genuinely reserved keyword (operator / statement starter) used as an
// identifier is reported as P0051 naming the keyword — not the old generic
// P0050/P0103 cascade.
test "reserved keyword as identifier diagnostic" {
  val asBinding = parse("package P\nfunc f(): Int {\n  let match = 5\n  return match\n}\n")
  assertTrue(hasDiagCode(asBinding, "P0051"), "reserved-kw: `let match` → P0051")
  val asParam = parse("package P\nfunc g(if: in Int): Int { 0 }\n")
  assertTrue(hasDiagCode(asParam, "P0051"), "reserved-kw: `if` param name → P0051")
}

test "a function named spawn is P0051 with a rename hint (#7936)" {
  val decl = parse("package P\nfunc spawn(a: in Int, b: in Int): Int { a + b }\n")
  assertTrue(hasDiagCode(decl, "P0051"), "func spawn -> P0051")
  val ext = parse("package P\n@externTarget(\"Host.spawn\")\nfunc spawn(a: in Int): Int = ()\n")
  assertTrue(hasDiagCode(ext, "P0051"), "an extern binding named spawn -> P0051")
  val ok = parse("package P\n@externTarget(\"Host.spawn\")\nfunc hostSpawn(a: in Int): Int = ()\n")
  assertEqualInt(diagCount(ok), 0, "a renamed binding parses cleanly")
  val msg = diagMessageOf(decl, "P0051")
  assertTrue(Str.contains(msg, "@externTarget"), "the message points at @externTarget (" + msg + ")")
}

// ─────────────────────────────────────────────────────────────────────────────
// CST tests (Phase 5 §M5.1 stage 5' — red/green CST foundation).
//
// The parser now builds a lossless concrete syntax tree alongside the
// AST.  These tests verify:
//   * The root is `SkSourceFile`.
//   * Every byte of the input source survives `nodeSourceText` —
//     including comments (line + block) and whitespace.
//   * `RedNode` traversal yields children with non-decreasing offsets.
// ─────────────────────────────────────────────────────────────────────────────
func syntaxKindName(k: in SyntaxKind): String {
  match k {
    case SkSourceFile -> "source_file"
    case SkModuleDocSection -> "module_doc"
    case SkFileAnnotationsSection -> "file_anns"
    case SkPackageDecl -> "package_decl"
    case SkImportSection -> "import_section"
    case SkImportDecl -> "import_decl"
    case SkItemSection -> "item_section"
    case SkItem -> "item"
    case SkAnnotation -> "annotation"
    case SkRaw -> "raw"
    case SkBlock -> "block"
    case SkStatement -> "statement"
    case SkExpr -> "expr"
    case SkContractClause -> "contract_clause"
  }
}

/// Count direct CST children of a green node by `kind`.  Used to
/// assert that the structural shape matches the parsed source
/// without locking the test to specific child positions.
func countChildrenOfKind(n: in GreenNode, want: in SyntaxKind): Int {
  var c = 0
  var i = 0
  while i < n.children.count {
    match n.children[i] {
      case GcNode(child) -> {
        if syntaxKindName(child.kind) == syntaxKindName(want) {
          c = c + 1
        }
      }
      case GcToken(_) -> {
      }
    }
    i = i + 1
  }
  c
}

/// Find the first direct CST child of `n` whose kind matches `want`,
/// or panic.  The CST is structurally fixed at the file/import/item
/// granularity so callers know the child exists.
func findChild(n: in GreenNode, want: in SyntaxKind): GreenNode {
  var i = 0
  while i < n.children.count {
    match n.children[i] {
      case GcNode(child) -> {
        if syntaxKindName(child.kind) == syntaxKindName(want) {
          return child
        }
      }
      case GcToken(_) -> {
      }
    }
    i = i + 1
  }
  panic("no child of kind " + syntaxKindName(want))
}

test "cst root kind" {
  val src = "package P\n"
  val pr = parse(src)
  assertEqual(syntaxKindName(pr.cst.kind), "source_file", "cst: root is source_file")
}

test "cst lossless" {
  // Source includes a doc comment, a line comment, a block comment,
  // and irregular indentation — the round-trip must reproduce every
  // byte (post CR/LF normalisation).
  val src = "//! module doc\n" + "package P\n" + "\n" + "// pre-import line comment\n" +
    "import Std.Core /* trailing block */\n" +
    "\n" +
    "/// item doc\n" +
    "@pure\n" +
    "func add(x: in Int, y: in Int): Int {\n" +
    "  // body comment\n" +
    "  x + y\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "cst-lossless: no diagnostics")
  val rebuilt = nodeSourceText(pr.source, pr.cst)
  assertEqual(rebuilt, src, "cst-lossless: byte-faithful round-trip")
}

test "cst shape" {
  val src = "package P\nimport Std.Core\nfunc f(): Unit { }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "cst-shape: no diagnostics")
  val root = pr.cst
  assertEqualInt(countChildrenOfKind(root, SkPackageDecl), 1, "cst-shape: one package_decl")
  assertEqualInt(countChildrenOfKind(root, SkImportSection), 1, "cst-shape: one import_section")
  assertEqualInt(countChildrenOfKind(root, SkItemSection), 1, "cst-shape: one item_section")
  val imports = findChild(root, SkImportSection)
  assertEqualInt(countChildrenOfKind(imports, SkImportDecl), 1, "cst-shape: one import_decl")
  val items = findChild(root, SkItemSection)
  assertEqualInt(countChildrenOfKind(items, SkItem), 1, "cst-shape: one item")
}

test "cst empty source lossless" {
  val pr = parse("")
  assertEqual(syntaxKindName(pr.cst.kind), "source_file", "cst-empty: still a source_file")
  assertEqual(nodeSourceText(pr.source, pr.cst), "", "cst-empty: empty round-trip")
}

test "cst width matches text" {
  val src = "package P\nfunc f(): Unit { }\n"
  val pr = parse(src)
  assertEqualInt(pr.cst.width, src.length, "cst-width: width equals source length")
}

test "red root offsets" {
  // Red-tree wrapper: the root sits at offset 0, and every child's
  // offset is the running sum of its preceding siblings' widths.
  val src = "package P\nimport Std.Core\n"
  val pr = parse(src)
  val red = makeRedRoot(pr.cst)
  assertEqualInt(red.offset, 0, "red-root: offset 0")
  val kids = redChildren(red)
  // First kid at 0, monotonic non-decreasing offsets thereafter.
  assertTrue(kids.count > 0, "red-root: has children")
  var prev = -1
  var i = 0
  while i < kids.count {
    val o = match kids[i] { case RcToken(_, _, off) -> off; case RcNode(node) -> node.offset }
    assertTrue(o >= prev, "red-root: offsets monotonic")
    prev = o
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// CST per-expression / per-statement / per-block / per-contract granularity
// (Phase 5 §M5.3 stage 6, D-progress-142).
// ─────────────────────────────────────────────────────────────────────────────
@pure
func skName(k: in SyntaxKind): String {
  match k {
    case SkSourceFile -> "source_file"
    case SkModuleDocSection -> "module_doc"
    case SkFileAnnotationsSection -> "file_anns"
    case SkPackageDecl -> "package"
    case SkImportSection -> "import_section"
    case SkImportDecl -> "import"
    case SkItemSection -> "item_section"
    case SkItem -> "item"
    case SkAnnotation -> "annotation"
    case SkBlock -> "block"
    case SkStatement -> "statement"
    case SkExpr -> "expr"
    case SkContractClause -> "contract"
    case SkRaw -> "raw"
  }
}

/// Walk a green tree and count occurrences of each `SyntaxKind`
/// across the whole sub-tree (root included).  `target` matches any
/// node with that kind.
func countKind(n: in GreenNode, target: in SyntaxKind): Int {
  var hit = 0
  if skName(n.kind) == skName(target) {
    hit = 1
  }
  var i = 0
  while i < n.children.count {
    match n.children[i] {
      case GcNode(child) -> {
        hit = hit + countKind(child, target)
      }
      case GcToken(_) -> {
      }
    }
    i = i + 1
  }
  hit
}

test "cst has sk block inside func" {
  val pr = parse("package P\nfunc f(): Unit { val a = 1 }\n")
  val n = countKind(pr.cst, SkBlock)
  assertTrue(n >= 1, "CST: at least one SkBlock inside func")
}

test "cst has sk statement inside func" {
  val pr = parse("package P\nfunc f(): Unit { val a = 1; val b = 2 }\n")
  val n = countKind(pr.cst, SkStatement)
  assertTrue(n >= 2, "CST: each statement gets its own SkStatement node")
}

test "cst has sk expr inside statement" {
  // `parseExpr` is the wrapper-bearing entry — sub-precedence
  // helpers (`parseImpliesExpr`, `parseAddExpr`, etc.) don't re-enter
  // it, so a single binary expression like `1 + 2` produces only one
  // SkExpr node (the init).  Parens, function args, indices, and
  // explicit subscripts re-enter `parseExpr`, yielding nested
  // SkExpr nodes — exercise that here.
  val pr = parse("package P\nfunc f(): Int { val a = (1 + 2); a }\n")
  val n = countKind(pr.cst, SkExpr)
  // At minimum: the `(1 + 2)` init's outer parseExpr, the inner
  // parenthesised parseExpr, and the trailing-expression `a` —
  // three SkExpr nodes.
  assertTrue(n >= 3, "CST: SkExpr nests across paren / sub-expr boundaries")
}

test "cst has sk contract clause" {
  val src = "package P\nfunc divide(x: in Int, y: in Int): Int\n" +
    "  requires: y != 0\n  ensures: result * y == x\n  { x / y }\n"
  val pr = parse(src)
  val n = countKind(pr.cst, SkContractClause)
  assertTrue(n == 2, "CST: two contract clauses (requires + ensures)")
}

test "cst no sk contract clause when absent" {
  val pr = parse("package P\nfunc f(): Int { 0 }\n")
  val n = countKind(pr.cst, SkContractClause)
  assertEqualInt(n, 0, "CST: no SkContractClause node when no clauses")
}

test "cst shape is lossless" {
  // Per-expression / per-statement granularity must keep the green
  // tree's lossless guarantee — `nodeSourceText` reproduces the
  // input byte-for-byte (modulo CR/LF normalisation).
  val src = "package P\nfunc f(): Int {\n  val a = 1 + 2\n  a\n}\n"
  val pr = parse(src)
  val rendered = nodeSourceText(pr.source, pr.cst)
  assertEqual(rendered, pr.source, "CST: lossless round-trip with finer granularity")
}

// #425 item 3: peek/peekAt past the last token used to return a
// synthetic TEof with span 0:0, which made diagnostics raised against
// the synthetic token point at the start of the file.  The fix routes
// the out-of-bounds peeks through `syntheticEofSpan`, anchored at the
// real EOF's end position.
test "peek past eof uses source end" {
  val src = "package P\n"
  val lr = lex(src)
  var st = makeParseState(lr.tokens, lr.diagnostics)
  // Walk to one position past the last real token.
  while st.pos < lr.tokens.count {
    st.pos = st.pos + 1
  }
  val sp = peek(st).span
  val realEof = lr.tokens[lr.tokens.count - 1].span
  assertTrue(sp.startPos.offset == realEof.endPos.offset, "peek-past-EOF: span starts at real EOF end (not 0)")
  assertTrue(sp.endPos.offset == realEof.endPos.offset, "peek-past-EOF: span ends at real EOF end (not 0)")
  // The real EOF lives at offset 10 (`"package P\n"`); confirm the
  // synthetic span isn't the 0:0 placeholder the old code returned.
  assertTrue(sp.startPos.offset > 0, "peek-past-EOF: synthetic span is not 0:0")
}

// #425 item 5 / #1174: the bare literal `9223372036854775808` fires
// L0010 from the lexer (because the value only fits in Long as a bit
// pattern).  When the literal is the operand of unary minus, the
// parser cancels that L0010 — the wrapped pair represents
// Long.MinValue and is well-formed.  Verifies both the cancellation
// AND that an unrelated `9223372036854775808` in the same source
// keeps its diagnostic.
test "negation cancels min value abs diagnostic" {
  val src = "package P\nfunc f(): Long { -9223372036854775808 }\n"
  val pr = parse(src)
  var sawL0010 = false
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "L0010" {
      sawL0010 = true
    }
    i = i + 1
  }
  assertTrue(not sawL0010, "-9223372036854775808: L0010 cancelled by PreNeg wrapper")
}

test "bare min value abs keeps diagnostic" {
  val src = "package P\nfunc f(): Long { 9223372036854775808 }\n"
  val pr = parse(src)
  var sawL0010 = false
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "L0010" {
      sawL0010 = true
    }
    i = i + 1
  }
  assertTrue(sawL0010, "bare 9223372036854775808: L0010 preserved (no PreNeg wrapper)")
}

// #7847: every signed suffix's minimum is written as a unary minus applied
// to the magnitude one past its maximum.  That magnitude is L0010 from the
// lexer and is cancelled only when it is the direct operand of `-`, in any
// base; parenthesising it or using it bare keeps the diagnostic.
func l0010Count(src: in String): Int {
  val pr = parse(src)
  var n = 0
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "L0010" {
      n = n + 1
    }
    i = i + 1
  }
  n
}

test "negation cancels each signed suffix minimum diagnostic" {
  assertEqualInt(l0010Count("package P\nfunc f(): Byte { -128i8 }\n"), 0, "-128i8: clean")
  assertEqualInt(l0010Count("package P\nfunc f(): Int { -32768i16 }\n"), 0, "-32768i16: clean")
  assertEqualInt(l0010Count("package P\nfunc f(): Int { -2147483648i32 }\n"), 0, "-2147483648i32: clean")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Long { -9223372036854775808i64 }\n"),
    0,
    "-9223372036854775808i64: clean"
  )
  assertEqualInt(l0010Count("package P\nfunc f(): Byte { -0x80i8 }\n"), 0, "-0x80i8: clean")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Int { -0b1000_0000_0000_0000i16 }\n"),
    0,
    "-0b1000000000000000i16: clean"
  )
  assertEqualInt(l0010Count("package P\nfunc f(): Int { -0x8000_0000i32 }\n"), 0, "-0x80000000i32: clean")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Long { -0x8000_0000_0000_0000i64 }\n"),
    0,
    "-0x8000000000000000i64: clean"
  )
  assertEqualInt(
    l0010Count("package P\nfunc f(): Long { -0x8000_0000_0000_0000 }\n"),
    0,
    "unsuffixed -0x8000000000000000: clean"
  )
}

test "bare signed suffix minimum magnitude keeps diagnostic" {
  assertEqualInt(l0010Count("package P\nfunc f(): Byte { 128i8 }\n"), 1, "bare 128i8: L0010")
  assertEqualInt(l0010Count("package P\nfunc f(): Int { 32768i16 }\n"), 1, "bare 32768i16: L0010")
  assertEqualInt(l0010Count("package P\nfunc f(): Int { 2147483648i32 }\n"), 1, "bare 2147483648i32: L0010")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Long { 9223372036854775808i64 }\n"),
    1,
    "bare 9223372036854775808i64: L0010"
  )
  assertEqualInt(l0010Count("package P\nfunc f(): Int { 0x8000_0000i32 }\n"), 1, "bare 0x80000000i32: L0010")
  assertEqualInt(l0010Count("package P\nfunc f(): Byte { -(128i8) }\n"), 1, "-(128i8): parenthesised, L0010")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Int { 0 - 2147483648i32 }\n"),
    1,
    "0 - 2147483648i32: binary minus, L0010"
  )
  assertEqualInt(l0010Count("package P\nfunc f(): Byte { -129i8 }\n"), 1, "-129i8: below the minimum, L0010")
  assertEqualInt(
    l0010Count("package P\nfunc f(): Int { -2147483649i32 }\n"),
    1,
    "-2147483649i32: below the minimum, L0010"
  )
}

// `///` (item/outer doc) before `package` is left in the stream by
// `parseModuleDocComments` (which only harvests `//!`) — `parsePackageDecl`
// then surfaces a targeted P0020 pointing at `//!` instead of the bare
// "expected 'package'" message.  Without this assertion, a future refactor
// renaming `TDocComment` could silently revert the improved message.
test "doc comment before package diagnostic" {
  val src = "/// stray doc\npackage Foo\n"
  val pr = parse(src)
  var sawTargeted = false
  var i = 0
  while i < pr.diagnostics.count {
    val d = pr.diagnostics[i]
    if d.code == "P0020" and d.message.contains("//!") {
      sawTargeted = true
    }
    i = i + 1
  }
  assertTrue(sawTargeted, "P0020 for '///' before package mentions '//!' module-doc form")
}

test "peek at negative returns synthetic eof" {
  // `peekAt(st, k)` with k that places `pos + k` outside the token
  // window must also return the source-end-anchored synthetic EOF
  // rather than a 0:0 span.
  val src = "package P\n"
  val lr = lex(src)
  val st = makeParseState(lr.tokens, lr.diagnostics)
  val sp = peekAt(st, -1).span
  val realEof = lr.tokens[lr.tokens.count - 1].span
  assertTrue(sp.startPos.offset == realEof.endPos.offset, "peekAt(-1): span anchored at real EOF, not 0")
}

// ─────────────────────────────────────────────────────────────────────────────
// exists/forall disambiguation tests (#3693/#3716)
// Verify that exists/forall are allowed as function names via lookahead,
// not unconditionally treated as quantifier keywords.
// ─────────────────────────────────────────────────────────────────────────────
test "exists as function name in function call" {
  // `exists(bucket, key)` should parse as a function call, not a quantifier.
  val src = "package P\nfunc test(): Unit { val x = exists(bucket, key) }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "exists(args) parses as function call with no errors")
  assertEqualInt(itemCount(pr), 1, "exists function call: one item")
  assertEqual(firstItemKindName(pr), "func", "exists function call: item is func")
}

test "forall as function name in function call" {
  // `forall(args)` should parse as a function call, not a quantifier.
  val src = "package P\nfunc test(): Unit { val x = forall(vec, pred) }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "forall(args) parses as function call with no errors")
  assertEqualInt(itemCount(pr), 1, "forall function call: one item")
  assertEqual(firstItemKindName(pr), "func", "forall function call: item is func")
}

test "exists as quantifier expression still works" {
  // `exists(x: Int) x > 5` should still parse as a quantifier, not a function call.
  val src = "package P\nfunc f(): Bool\n  requires: exists(n: Int) n > 5\n{ true }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "quantifier exists(x: T) body parses correctly")
  assertEqualInt(itemCount(pr), 1, "quantifier: one item")
}

test "forall as quantifier expression still works" {
  // `forall(x: Int) x >= 0` should still parse as a quantifier.
  val src = "package P\nfunc f(): Bool\n  ensures: forall(n: Int) n >= 0\n{ true }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "quantifier forall(x: T) body parses correctly")
  assertEqualInt(itemCount(pr), 1, "quantifier: one item")
}

// #8322: braces after `implies` are the body's block, not a lambda.
func firstEnsuresQuantBody(pr: in ParseResult): String {
  match pr.file.items[0].kind {
    case IFunc(fd) -> match fd.contracts[0] {
      case CCEnsures(ex, _) -> match ex.kind {
        case EForall(_, _, body, form) -> quantBodyShape(body, form)
        case EExists(_, _, body, form) -> quantBodyShape(body, form)
        case _ -> "not a quantifier"
      }
      case _ -> "not an ensures clause"
    }
    case _ -> "not a function"
  }
}

func quantBodyShape(body: in Expr, form: in QuantBodyForm): String {
  val formName = match form { case QBodyImplies -> "implies"; case QBodyBraced -> "braced"; case QBodyBare -> "bare" }
  val kindName = match body.kind { case EBlock(_) -> "block"; case ELambda(_, _) -> "lambda"; case _ -> "expr" }
  formName + " " + kindName
}

test "a braced body after implies is a block" {
  val pr = parse("package P\nfunc f(): Bool\n  ensures: forall (k: Byte) implies { k == k }\n{ true }\n")
  assertEqualInt(diagCount(pr), 0, "implies { e }: no diagnostics")
  assertEqual(firstEnsuresQuantBody(pr), "implies block", "implies { e }: block body, implies form")
  val pr2 = parse("package P\nfunc f(): Bool\n  ensures: exists (k: Byte) where k > 0u8 implies { k == k }\n{ true }\n")
  assertEqualInt(diagCount(pr2), 0, "where … implies { e }: no diagnostics")
  assertEqual(firstEnsuresQuantBody(pr2), "implies block", "where … implies { e }: block body")
  val pr3 = parse("package P\nfunc f(): Bool\n  ensures: forall (k: Byte) implies k == k\n{ true }\n")
  assertEqual(firstEnsuresQuantBody(pr3), "implies expr", "implies e: expression body")
  val pr4 = parse("package P\nfunc f(): Bool\n  ensures: forall (k: Byte) { k == k }\n{ true }\n")
  assertEqual(firstEnsuresQuantBody(pr4), "braced block", "{ e }: braced block body")
}

test "a body or right operand after implies may start on the next line" {
  val q = "package P\nfunc f(xs: in slice[Int]): Bool\n  requires: forall (i: Int) where i >= 0 implies\n    xs[i] >= 0\n{ true }\n"
  assertEqualInt(diagCount(parse(q)), 0, "quantifier: expression body on the next line")
  val qb = "package P\nfunc f(xs: in slice[Int]): Bool\n  requires: forall (i: Int) where i >= 0 implies\n    { xs[i] >= 0 }\n{ true }\n"
  assertEqual(firstRequiresQuantBody(parse(qb)), "implies block", "quantifier: block body on the next line")
  val b = "package P\nfunc f(n: in Int): Bool\n  requires: n > 0 implies\n    n >= 1\n{ true }\n"
  assertEqualInt(diagCount(parse(b)), 0, "binary implies: right operand on the next line")
}

func firstRequiresQuantBody(pr: in ParseResult): String {
  match pr.file.items[0].kind {
    case IFunc(fd) -> match fd.contracts[0] {
      case CCRequires(ex, _) -> match ex.kind {
        case EForall(_, _, body, form) -> quantBodyShape(body, form)
        case _ -> "not a quantifier"
      }
      case _ -> "not a requires clause"
    }
    case _ -> "not a function"
  }
}

test "a braced right operand of implies is a block" {
  val pr = parse("package P\nfunc f(n: in Int): Bool\n  requires: n > 0 implies { n >= 1 }\n{ true }\n")
  assertEqualInt(diagCount(pr), 0, "a implies { b }: no diagnostics")
  val shape = match pr.file.items[0].kind {
    case IFunc(fd) -> match fd.contracts[0] {
      case CCRequires(ex, _) -> match ex.kind {
        case EBinop(op, _, rhs) -> match op {
          case BImplies -> match rhs.kind {
            case EBlock(_) -> "block"
            case ELambda(_, _) -> "lambda"
            case _ -> "expr"
          }
          case _ -> "not implies"
        }
        case _ -> "not a binop"
      }
      case _ -> "not requires"
    }
    case _ -> "not a function"
  }
  assertEqual(shape, "block", "a implies { b }: the right operand is a block")
}

// #8322: the closing brace of a braced `implies` body ends the expression;
// an operator or postfix after it is one P0347 at that token, nothing more.
func onlyP0347(src: in String, label: in String): Unit {
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 1, label + ": exactly one diagnostic")
  assertTrue(hasDiagCode(pr, "P0347"), label + ": P0347")
}

test "an operator or postfix after a braced implies body is P0347" {
  val head = "package P\nfunc f(a: in Bool, b: in Bool, c: in Bool, xs: in slice[Int]): Bool\n  requires: "
  val tail = "\n{\n  true\n}\n"
  onlyP0347(head + "a implies { b } and c" + tail, "binary, and")
  onlyP0347(head + "a implies { b } or c" + tail, "binary, or")
  onlyP0347(head + "a implies { b } implies c" + tail, "binary, implies")
  onlyP0347(head + "a implies { b } == true" + tail, "binary, ==")
  onlyP0347(head + "a implies { xs }.isEmpty()" + tail, "binary, member call")
  onlyP0347(head + "forall (k: Byte) implies { k == k } and true" + tail, "quantifier, and")
  onlyP0347(head + "exists (k: Byte) where k > 0u8 implies { k == k }.toString()" + tail, "quantifier, member call")
  onlyP0347(
    "package P\nfunc g(a: in Bool, b: in Bool, c: in Bool): Bool {\n  val x = a implies { b } and c\n  x\n}\n",
    "val in a body"
  )
  val pr = parse(head + "a implies { b } and c" + tail)
  assertEqualInt(pr.diagnostics[0].span.startPos.column, 29, "reported at the operator")
}

test "a parenthesised braced implies may be continued" {
  val head = "package P\nfunc f(a: in Bool, b: in Bool, c: in Bool): Bool\n  requires: "
  val tail = "\n{\n  true\n}\n"
  for clause in ["(a implies { b }) and c", "(a implies { b }) == c", "c and (a implies { b }) and c", "(forall (k: Byte) implies { k == k }) and c", "a implies { b }"] {
    assertEqualInt(diagCount(parse(head + clause + tail)), 0, clause)
  }
}

// #7228: a quantifier outside a contract or invariant clause is P0344 (it
// cannot be evaluated); `exists(x)` as an ordinary call is unaffected.
test "a quantifier outside a contract clause is P0344" {
  val pr = parse("package P\nval x: Bool = exists(n: Int) n > 5\n")
  assertTrue(hasDiagCode(pr, "P0344"), "exists in a val initializer: P0344")
  val pr2 = parse(
    "package P\nfunc f(): Unit {\n  var i = 0\n  while i < 3\n    invariant: forall(k: Int) k >= 0\n  {\n    i = i + 1\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr2), 0, "a quantifier in a loop invariant is allowed")
  val pr3 = parse("package P\nfunc f(p: String): Bool = exists(p)\n")
  assertEqualInt(diagCount(pr3), 0, "exists(p) is an ordinary call")
}

// #7404: a `when:` barrier is evaluated at runtime, so a quantifier in one
// is P0344 too.
test "a quantifier in a when: barrier is P0344" {
  val pr = parse(
    "package P\nprotected type Q {\n  var n: Int = 0\n  entry put(x: in Int): Unit\n    when: exists(i: Int) i > n\n  {\n    n = x\n  }\n}\n"
  )
  assertTrue(hasDiagCode(pr, "P0344"), "exists in a when: barrier")
  val ok = parse(
    "package P\nprotected type Q {\n  var n: Int = 0\n  entry put(x: in Int): Unit\n    when: n < 10\n  {\n    n = x\n  }\n}\n"
  )
  assertEqualInt(diagCount(ok), 0, "a plain barrier parses")
}

// ─────────────────────────────────────────────────────────────────────────────
// nested satisfies tests
// ─────────────────────────────────────────────────────────────────────────────
func testTypeExprName(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> modulePathJoin(path.segments)
    case TGenericApp(head, _) -> modulePathJoin(head.segments)
    case _ -> "<other>"
  }
}

test "nested satisfies basic desugaring" {
  val src = "package P\n" + "impl PostgresUserRepository {\n" + "  satisfies Repository {\n" +
    "    func findById(): Unit {}\n" +
    "  }\n" +
    "  satisfies Disposable {\n" +
    "    func dispose(): Unit {}\n" +
    "  }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "nested-basic: no diagnostics")
  assertEqualInt(itemCount(pr), 2, "nested-basic: desugars to 2 items")

  match pr.file.items[0].kind {
    case IImpl(decl) -> {
      assertEqual(testTypeExprName(decl.target), "PostgresUserRepository", "nested-basic: target 1")
      assertEqual(modulePathJoin(decl.iface.head.segments), "Repository", "nested-basic: iface 1")
      assertEqualInt(decl.members.count, 1, "nested-basic: members 1")
    }
    case _ -> {
      assertTrue(false, "nested-basic: item 0 should be an impl")
    }
  }

  match pr.file.items[1].kind {
    case IImpl(decl) -> {
      assertEqual(testTypeExprName(decl.target), "PostgresUserRepository", "nested-basic: target 2")
      assertEqual(modulePathJoin(decl.iface.head.segments), "Disposable", "nested-basic: iface 2")
      assertEqualInt(decl.members.count, 1, "nested-basic: members 2")
    }
    case _ -> {
      assertTrue(false, "nested-basic: item 1 should be an impl")
    }
  }
}

test "nested satisfies metadata inheritance" {
  val src = "package P\n" + "/// Outer class doc\n" + "@outer\n" + "impl PostgresUserRepository {\n" +
    "  /// Inner satisfies doc\n" +
    "  @inner\n" +
    "  satisfies Repository {\n" +
    "    func findById(): Unit {}\n" +
    "  }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "nested-meta: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "nested-meta: 1 item")

  val item = pr.file.items[0]
  // Verify doc comments are merged
  assertEqualInt(item.docComments.count, 2, "nested-meta: should inherit outer and inner doc comments")
  assertTrue(item.docComments[0].text.contains("Outer class doc"), "nested-meta: outer doc matches")
  assertTrue(item.docComments[1].text.contains("Inner satisfies doc"), "nested-meta: inner doc matches")

  // Verify annotations are merged
  assertEqualInt(item.annotations.count, 2, "nested-meta: should inherit outer and inner annotations")
  assertEqual(modulePathJoin(item.annotations[0].name.segments), "outer", "nested-meta: outer annotation name")
  assertEqual(modulePathJoin(item.annotations[1].name.segments), "inner", "nested-meta: inner annotation name")
}

test "nested satisfies with outer and inner generics" {
  val src = "package P\n" + "impl[T] UserRepository[T] {\n" + "  satisfies Repository[T] {\n" +
    "    func findById(): T {}\n" +
    "  }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "nested-generics: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "nested-generics: 1 item")

  match pr.file.items[0].kind {
    case IImpl(decl) -> {
      match decl.generics {
        case Some(gps) -> {
          assertEqualInt(gps.params.count, 1, "nested-generics: param count")
          match gps.params[0] {
            case GPType(name, _) -> assertEqual(name, "T", "nested-generics: param name T")
            case _ -> assertTrue(false, "nested-generics: expected GPType")
          }
        }
        case None -> assertTrue(false, "nested-generics: should have merged generics")
      }
    }
    case _ -> assertTrue(false, "nested-generics: item 0 is an impl")
  }
}

test "nested satisfies syntax error cases" {
  // 1. Missing '{' to start the nested satisfies block
  val src1 = "package P\nimpl PostgresUserRepository\n  satisfies Repository {}\n"
  val pr1 = parse(src1)
  assertTrue(diagCount(pr1) > 0, "missing brace: should produce diagnostic errors")
  var sawP0181 = false
  var i = 0
  while i < pr1.diagnostics.count {
    if pr1.diagnostics[i].code == "P0181" {
      sawP0181 = true
    }
    i = i + 1
  }
  assertTrue(sawP0181, "missing brace: P0181 raised")

  // 2. Missing 'satisfies' keyword
  val src2 = "package P\nimpl PostgresUserRepository {\n  Repository {}\n}\n"
  val pr2 = parse(src2)
  assertTrue(diagCount(pr2) > 0, "missing satisfies: should produce diagnostic errors")
  var sawP0182 = false
  i = 0
  while i < pr2.diagnostics.count {
    if pr2.diagnostics[i].code == "P0182" {
      sawP0182 = true
    }
    i = i + 1
  }
  assertTrue(sawP0182, "missing satisfies: P0182 raised")

  // 3. Missing '}' to close nested satisfies block
  val src3 = "package P\nimpl PostgresUserRepository {\n  satisfies Repository {}\n"
  val pr3 = parse(src3)
  assertTrue(diagCount(pr3) > 0, "unclosed block: should produce diagnostic errors")
  var sawP0183 = false
  i = 0
  while i < pr3.diagnostics.count {
    if pr3.diagnostics[i].code == "P0183" {
      sawP0183 = true
    }
    i = i + 1
  }
  assertTrue(sawP0183, "unclosed block: P0183 raised")
}

test "flat impl basic parsing" {
  val src = "package P\nimpl Repository for PostgresUserRepository {\n  func findById(): Unit {}\n}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "flat-basic: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "flat-basic: 1 item")
}

test "flat impl firstItemKindName" {
  val src = "package P\nimpl Repository for PostgresUserRepository {\n  func findById(): Unit {}\n}\n"
  val pr = parse(src)
  assertEqual(firstItemKindName(pr), "impl", "flat-basic: first item kind name")
}

// ─────────────────────────────────────────────────────────────────────────────
// `extern func` — the native-target C-ABI declaration form (D-N-007).
// ─────────────────────────────────────────────────────────────────────────────
test "extern func parses with params, return type, and symbol" {
  val src = "package P\nextern func write(fd: Int, buf: NativePtr[Byte], n: Long): Long = \"write\"\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "extern func: no diagnostics")
  assertEqualInt(itemCount(pr), 1, "extern func: 1 item")
  assertEqual(firstItemKindName(pr), "extern_func", "extern func: item kind")
  match pr.file.items[0].kind {
    case IExternFunc(decl) -> {
      assertEqual(decl.name, "write", "extern func: name")
      assertEqualInt(decl.params.count, 3, "extern func: three params")
      assertEqual(decl.symbol, "write", "extern func: symbol string")
      match decl.ret {
        case Some(_) -> assertTrue(true, "extern func: return type present")
        case None -> assertTrue(false, "extern func: return type present")
      }
    }
    case _ -> assertTrue(false, "extern func: expected IExternFunc")
  }
}

test "extern func without return type parses" {
  val src = "package P\nextern func free(ptr: NativePtr[Byte]) = \"free\"\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "extern func unit: no diagnostics")
  match pr.file.items[0].kind {
    case IExternFunc(decl) -> {
      match decl.ret {
        case Some(_) -> assertTrue(false, "extern func unit: no declared return type")
        case None -> assertTrue(true, "extern func unit: no declared return type")
      }
    }
    case _ -> assertTrue(false, "extern func unit: expected IExternFunc")
  }
}

test "extern func missing symbol raises P0275" {
  val src = "package P\nextern func strlen(s: NativePtr[Byte]): Long\n"
  val pr = parse(src)
  var sawP0275 = false
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "P0275" {
      sawP0275 = true
    }
    i = i + 1
  }
  assertTrue(sawP0275, "extern func: P0275 raised without '= \"symbol\"'")
}

test "extern func non-string symbol raises P0276" {
  val src = "package P\nextern func strlen(s: NativePtr[Byte]): Long = strlen\n"
  val pr = parse(src)
  var sawP0276 = false
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "P0276" {
      sawP0276 = true
    }
    i = i + 1
  }
  assertTrue(sawP0276, "extern func: P0276 raised for a bare identifier symbol")
}

// #4748/#4820: parenthesised lambda param lists (`{ (k, v) -> ... }`,
// grammar.ebnf LambdaParams alternative 3).
test "lambda: parenthesised param list parses clean" {
  val pr = parse("package P\nfunc f(): Int {\n  val g = { (k, v) -> k + v }\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `{ (k, v) -> ... }` parses clean")
}

// #4818: a failed tentative paren-param parse must not leave stale entries
// in the speculative param list. `(x + y)` looks like a param list up to
// `x`, then fails at `+` — exercising the backtrack-and-truncate path added
// alongside the parenthesised-param feature.
test "lambda: parenthesised expression body does not leak speculative params" {
  val pr = parse("package P\nfunc f(): Int {\n  val x = 1\n  val y = 2\n  val g = { (x + y) }\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `{ (x + y) }` backtracks to a plain block body cleanly")
}

// #4830: a distinct backtrack path from the one above — an ident list that
// parses cleanly and is followed by `)`, but with no `->` after it. The
// speculative param parse succeeds (`(x)` matches ident-list-then-RParen),
// but the arrow check fails, so the parser resets to before `(` and the
// body parser must parse `(x)` as a parenthesised expression instead of
// leaking the speculative single-param list.
test "lambda: paren-param form without arrow backtracks to expression body" {
  val pr = parse("package P\nfunc f(): Int {\n  val x = 1\n  val g = { (x) }\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `{ (x) }` backtracks cleanly to a block body")
}

// #4829: additional parenthesised-param forms not covered above — the
// zero-param `()` list, and a param with an explicit type annotation.
test "lambda: empty parenthesised param list parses clean" {
  val pr = parse("package P\nfunc f(): Int {\n  val g = { () -> 5 }\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `{ () -> 5 }` parses clean")
}

test "lambda: parenthesised param with type annotation parses clean" {
  val pr = parse("package P\nfunc f(): Int {\n  val g = { (k: String) -> k }\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `{ (k: String) -> k }` parses clean")
}

// #4748: bare (non-`{ }`-wrapped) parenthesised lambda literals used
// directly in call-argument position. Before the fix, `parsePrimaryExpr`'s
// `LParen` case always resolved `(k, v)` to a tuple/grouped expression, so
// a following `->` was unexpected and raised P0080 ("expected ')' to close
// call argument list") followed by a cascade of P0050s.
test "lambda: bare two-param form parses clean as a call argument" {
  val pr = parse("package P\nfunc f(): Int {\n  val r = mapForEach(m, (k, v) -> k + v)\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `(k, v) -> ...` as a bare call argument parses clean")
}

test "lambda: bare three-param form parses clean as a call argument" {
  val pr = parse("package P\nfunc f(): Int {\n  val r = fold3(m, (a, b, c) -> a + b + c)\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `(a, b, c) -> ...` as a bare call argument parses clean")
}

test "lambda: bare single-param form parses clean as a call argument" {
  val pr = parse("package P\nfunc f(): Int {\n  val r = apply(x, (v) -> v + 1)\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `(v) -> ...` as a bare call argument parses clean")
}

// #5646: the empty-parens case is parsed separately from the general
// tuple/paren path (it would otherwise become the `()` Unit literal), so it
// needs its own arrow lookahead to support the zero-param bare form.
test "lambda: bare zero-param form parses clean as a call argument" {
  val pr = parse("package P\nfunc f(): Int {\n  val r = callIt(() -> 42)\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `() -> ...` as a bare call argument parses clean")
}

// A bare `()` not followed by `->` must still parse as the Unit literal.
test "lambda: bare empty parens without arrow still parses as Unit literal" {
  val pr = parse("package P\nfunc f(): Unit {\n  val r = ()\n}\n")
  assertEqualInt(diagCount(pr), 0, "`()` without a following arrow parses as the Unit literal")
}

// #5667: a match-arm guard that's just a parenthesised bare identifier
// must not let the bare-lambda reinterpretation (#4748/#5646) swallow the
// arm's own `->` separator (previously a P0202 "expected '->'" cascade).
test "lambda: parenthesised match-arm guard does not swallow the arm arrow" {
  val pr = parse(
    "package P\nfunc f(x: Int): Int {\n  val flag = x > 0\n  return match x {\n    case y if (flag) -> 1\n    case _ -> 2\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "guard `if (flag) -> ...` parses clean, arrow belongs to the match arm")
}

// A guard containing a nested bare-lambda call argument must still get the
// ordinary lambda treatment — only the guard's own outermost primary
// expression is suppressed, not everything inside it.
test "lambda: bare-lambda call argument nested inside a match-arm guard still parses as a lambda" {
  val pr = parse(
    "package P\nfunc f(xs: List[Int]): Int {\n  return match xs {\n    case ys if ys.any((y) -> y > 0) -> 1\n    case _ -> 2\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "nested `(y) -> y > 0` call argument inside a guard still parses clean")
}

// #5667: a bare `(x) -> rhs` statement is an SRule (stub-builder rule), not
// a discarded lambda literal — the statement-level `->` detection
// (parseExprStatement) must not have its arrow swallowed either.
test "lambda: bare-paren statement followed by arrow parses as a rule, not a discarded lambda" {
  val pr = parse("package P\nfunc f(): Unit {\n  (x) -> x\n}\n")
  assertEqualInt(diagCount(pr), 0, "`(x) -> x` as a bare statement parses clean")
}

// A statement containing a nested bare-lambda call argument must still get
// the ordinary lambda treatment (parseStatementLeadExpr's retry only fires
// when the WHOLE statement parses to a bare top-level ELambda, which a
// call like `xs.forEach(...)` never does).
test "lambda: bare-lambda call argument nested inside a plain statement still parses as a lambda" {
  val pr = parse("package P\nfunc f(xs: List[Int]): Unit {\n  xs.forEach((x) -> println(toString(x)))\n}\n")
  assertEqualInt(diagCount(pr), 0, "nested `(x) -> ...` call argument inside a statement still parses clean")
}

// #5668: a COMPOUND match-arm guard ending in a parenthesised bare
// identifier must not let the bare-lambda reinterpretation swallow the
// arm's own `->` either — the original #5667 fix only protected the
// guard's very first primary expression (here, `flag`), leaving the
// trailing `(cond)` free to misparse once precedence-climbing reached it.
test "lambda: compound match-arm guard ending in a parenthesised identifier does not swallow the arm arrow" {
  val pr = parse(
    "package P\nfunc f(x: Int): Int {\n  val flag = true\n  val cond = x > 0\n  return match x {\n    case y if flag and (cond) -> 1\n    case _ -> 2\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "guard `if flag and (cond) -> ...` parses clean")
}

// #5672: a guard that combines BOTH a legitimate nested bare-lambda call
// argument (`xs.any((v) -> v > 0)`) AND a separately-ambiguous trailing
// paren-group (`and (flag)`) in the SAME expression. The #5667/#5668 retry
// held `suppressArrowLambda` as a single flag for the whole retry parse, so
// fixing the trailing `(flag)` ambiguity also broke the nested `(v) -> ...`
// lambda, producing a P0080/P0201/P0202/P0051 cascade. `parseDelimitedExpr`
// scopes suppression to genuine tail position (clearing/restoring it around
// the call-argument parse) so both are handled correctly at once.
test "lambda: guard with both a nested lambda call argument and a trailing ambiguous paren-group parses clean" {
  val pr = parse(
    "package P\nfunc classify(y: Int, xs: List[Int], flag: Bool): Int {\n  match y {\n    case y if xs.any((v) -> v > 0) and (flag) -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "guard `if xs.any((v) -> v > 0) and (flag) -> ...` parses clean")
}

// #6601: the #5672 fix scoped `suppressArrowLambda` to genuine tail position
// only at the call-argument/list/tuple/interpolation-hole/`old(...)` sites
// `parseDelimitedExpr` was applied to — NOT at `parseBlock`'s statements or
// `parseIfExpr`/`parseMatchExpr`'s own bounded sub-expressions. A guard's
// trailing ambiguous `(flag)` still triggers the suppressed retry, but this
// time the ambiguous paren-group is reached via an `if`-expression instead
// of a call argument: the retry's suppression used to leak into the block
// statement `val f = (x) -> x > 0`, wrongly parsing `(x)` as a plain paren
// group and leaving the guard's own `-> x > 0` dangling (a
// P0080/P0201/P0202/P0051 cascade). `parseDelimitedStmt` (parseBlock) and
// `parseDelimitedExpr` (parseMatchExpr's scrutinee) now clear suppression
// for these bounded contexts too.
test "lambda: guard containing an if-block statement with a nested lambda, plus a trailing ambiguous paren-group, parses clean" {
  val pr = parse(
    "package P\nfunc classify(y: Int, flag: Bool): Int {\n  match y {\n    case y if if flag { val f = (x) -> x > 0; f(y) } else { false } and (flag) -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(
    diagCount(pr),
    0,
    "guard `if if flag { val f = (x) -> x > 0; f(y) } else { false } and (flag) -> ...` parses clean"
  )
}

// #6601: same shape as the above parse-only check, but as REAL executable
// code in this `@test_module` file — `lyric test` compiles and runs this
// whole file, so a parser regression here fails the file's own compile,
// and the `test` block below asserts the guard/nested-lambda actually
// produce the right runtime values (not just a clean parse).
//
// `f` differs from the parse-only test's literal `(x) -> x > 0` in two
// ways, both to dodge MSIL codegen limitations that are orthogonal to the
// parser bug under test here (confirmed independently: neither reproduces
// without a `val`-bound lambda, and both predate this change):
//   - `x` is deliberately unused (the body reads the captured outer `y`
//     instead). The bare-paren lambda reinterpretation this test targets
//     (`parsePrimaryExpr`'s `LParen` case) never supports a `: Type`
//     annotation on its param (only the `{ x: Int -> … }` bracket form
//     does; see `exprAsLambdaParam`), and an un-annotated *used* param
//     outside a direct higher-order-function call isn't yet supported by
//     MSIL codegen (#1939) — propagation only triggers when a lambda
//     LITERAL is itself a call argument, never through a `val`'s own type
//     annotation, so there is no annotated-and-still-bare-paren escape
//     hatch for a used param here.
//   - `f`'s `val` carries an explicit `(Int) -> Bool` type annotation. A
//     function-valued `val` relying on TYPE INFERENCE (no annotation) for
//     a lambda-literal initializer never registers in codegen's
//     `funcValRetTypes` (that registration only fires for a literal or
//     alias-resolved `TFunction` annotation — see decision-log
//     D-progress-738 / #5366, which fixed the bare-function-reference and
//     alias-typed cases but not a plain unannotated lambda-literal `val`),
//     so the later `f(y)` call's boxed `Func<...>.Invoke` result is never
//     unboxed — silently truthy regardless of the lambda's real body
//     (confirmed: even `val f = (x) -> false; f(y)` returns `true`).
//     Tracked in #6690. The explicit annotation here registers `f`
//     correctly and makes `f(y)` unbox to the real `Bool`.
// Both are pre-existing MSIL codegen gaps, unrelated to the parser fix;
// neither is addressed by this change (out of scope — see the PR/task
// notes). What this shape still fully exercises is the parser fix itself:
// a real local `val` binding whose initializer is the bare-paren lambda
// form (`parsePrimaryExpr`'s `LParen` reinterpretation, reached through
// `parseDelimitedStmt` around `parseBlock`'s statement loop), inside an
// `if`-block, inside a match-arm guard whose own trailing `(flag)` triggers
// the suppressed retry — plus a real call through the binding (`f(y)`)
// whose result genuinely varies with runtime state.
func classify6601(y: Int, flag: Bool): Int {
  match y {
    case y if if flag { val f: (Int) -> Bool = (x) -> y > 0; f(y) } else { false } and (flag) -> 1
    case _ -> 0
  }
}

test "lambda: #6601 repro runs correctly — guard picks the right arm and the nested lambda is invocable" {
  assertEqualInt(classify6601(5, true), 1, "positive y, flag true: guard true, arm 1 selected")
  assertEqualInt(
    classify6601(-5, true),
    0,
    "non-positive y, flag true: nested lambda call returns false, arm 1 not selected"
  )
  assertEqualInt(classify6601(5, false), 0, "flag false: if-branch not taken, guard false, arm 1 not selected")
}

// Exact shape from the issue repro: a bare two-param lambda whose body is a
// multi-line `{ ... }` block (not a single expression), as the second
// positional call argument.
test "lambda: bare two-param form with block body parses clean (issue repro)" {
  val pr = parse(
    "package P\nfunc f(): Int {\n  var total = 0\n  mapForEach(m, (k, v) -> {\n    total = total + v\n  })\n  return total\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "lambda: `(k, v) -> { ... }` block-body call argument parses clean")
}

// #6731: `parseIfExpr`'s ternary (`if … then … else …`) form deliberately
// parses `elseExpr` via plain `parseExpr`, NOT `parseDelimitedExpr` — unlike
// every other bounded sub-expression the #5672/#6601 fixes scoped
// suppression around (call args, list/tuple items, `cond`/`thenExpr`, block
// statements). The ternary else-branch has no closing token of its own, so
// it must keep inheriting the ambient `suppressArrowLambda` state from an
// enclosing guard/statement retry — delimiting it here would reintroduce
// the #5667/#5668 misparse for this one remaining call site. These two
// cases pin that invariant so a future "consistency fix" wrapping
// `elseExpr` in `parseDelimitedExpr` (matching every other call site in the
// same commit) fails loudly instead of silently regressing.
test "ternary: guard's trailing ambiguous paren-group inside a ternary else-branch still ends the guard, not a lambda (#6731)" {
  val pr = parse(
    "package P\nfunc classify(y: Int, flag: Bool, p: Bool, cond: Bool): Int {\n  match y {\n    case y if flag and if p then true else (cond) -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "guard `if flag and if p then true else (cond) -> ...` parses clean")
}

test "ternary: a legitimately-delimited nested lambda call argument inside a ternary else-branch parses clean (#6731)" {
  val pr = parse(
    "package P\nfunc classify(y: Int, xs: List[Int], flag: Bool, p: Bool): Int {\n  match y {\n    case y if flag and if p then true else xs.any((v) -> v > 0) -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "guard `if flag and if p then true else xs.any((v) -> v > 0) -> ...` parses clean")
}

// A tuple expression that happens to contain bare identifiers but has no
// trailing `->` must still parse as an ordinary tuple, not be mistaken for
// an (incomplete) lambda parameter list.
test "lambda: paren-list call argument without arrow still parses as a tuple" {
  val pr = parse("package P\nfunc f(): Int {\n  val r = g((a, b))\n  return 0\n}\n")
  assertEqualInt(diagCount(pr), 0, "lambda: `(a, b)` without `->` as a call argument still parses clean")
}

// ─────────────────────────────────────────────────────────────────────────────
// docs/58 (D121) — wire templates, contributes[T], include, config `from`.
// ─────────────────────────────────────────────────────────────────────────────
test "config from: instantiation clause parses onto ConfigDecl.from" {
  val pr = parse("package P\nconfig Assets from Web.StaticFiles {\n  root: String = \"./www\"\n}\n")
  assertEqualInt(diagCount(pr), 0, "config-from: parses clean")
  match pr.file.items[0].kind {
    case IConfig(cd) -> {
      match cd.from {
        case Some(mp) -> assertEqualInt(mp.segments.count, 2, "config-from: two-segment template path")
        case None -> assertTrue(false, "config-from: from clause captured")
      }
      assertEqualInt(cd.fields.count, 1, "config-from: override field captured")
    }
    case _ -> assertTrue(false, "config-from: item is IConfig")
  }
}

test "config without from keeps ConfigDecl.from = None" {
  val pr = parse("package P\nconfig Server {\n  port: Int = 8080\n}\n")
  assertEqualInt(diagCount(pr), 0, "plain config: parses clean")
  match pr.file.items[0].kind {
    case IConfig(cd) -> {
      match cd.from {
        case Some(_) -> assertTrue(false, "plain config: no from clause")
        case None -> assertTrue(true, "plain config: from is None")
      }
    }
    case _ -> assertTrue(false, "plain config: item is IConfig")
  }
}

func firstWireMembers(pr: in ParseResult): List[WireMember] {
  match pr.file.items[0].kind {
    case IWire(wd) -> wd.members
    case _ -> panic("firstWireMembers: first item is not a wire")
  }
}

test "contributes entry with continuation-line ordering clauses parses" {
  val pr = parse("package P\nwire W {\n  contributes[Mw] auth = make()\n    inside: logging\n    wraps: cors\n}\n")
  assertEqualInt(diagCount(pr), 0, "contributes: parses clean")
  val ms = firstWireMembers(pr)
  assertEqualInt(ms.count, 1, "contributes: one member")
  match ms[0] {
    case WMContributes(_, n, _, ordering, isSealed, _, _) -> {
      assertEqual(n, "auth", "contributes: entry name")
      assertEqualInt(ordering.count, 2, "contributes: both ordering clauses")
      assertTrue(not isSealed, "contributes: not sealed")
      match ordering[0] {
        case WOInside(on, _) -> assertEqual(on, "logging", "contributes: inside target")
        case _ -> assertTrue(false, "contributes: first clause is inside:")
      }
      match ordering[1] {
        case WOWraps(on, _) -> assertEqual(on, "cors", "contributes: wraps target")
        case _ -> assertTrue(false, "contributes: second clause is wraps:")
      }
    }
    case _ -> assertTrue(false, "contributes: member is WMContributes")
  }
}

test "sealed contributes parses with the sealed flag" {
  val pr = parse("package P\nwire W {\n  sealed contributes[Mw] auth = make()\n}\n")
  assertEqualInt(diagCount(pr), 0, "sealed contributes: parses clean")
  match firstWireMembers(pr)[0] {
    case WMContributes(_, _, _, _, isSealed, _, _) -> assertTrue(isSealed, "sealed contributes: flag set")
    case _ -> assertTrue(false, "sealed contributes: member is WMContributes")
  }
}

// The entry shape of the first wire member: "single", "each", "key:<k>".
func firstContribForm(pr: in ParseResult): String {
  match firstWireMembers(pr)[0] {
    case WMContributes(_, _, _, _, _, form, _) -> match form {
      case CFSingle -> "single"
      case CFEach -> "each"
      case CFKeyed(k, _) -> "key:" + k
    }
    case _ -> "<not contributes>"
  }
}

func firstContribName(pr: in ParseResult): String {
  match firstWireMembers(pr)[0] {
    case WMContributes(_, n, _, _, _, _, _) -> n
    case _ -> "<not contributes>"
  }
}

test "contributes each parses as a block entry with ordering" {
  val pr = parse("package P\nwire W {\n  sealed contributes[Mw] each plugins = loadAll()\n    inside: builtins\n}\n")
  assertEqualInt(diagCount(pr), 0, "each: parses clean")
  assertEqual(firstContribForm(pr), "each", "each: form")
  assertEqual(firstContribName(pr), "plugins", "each: entry name")
}

test "contributes key parses the string literal key" {
  val pr = parse("package P\nwire W {\n  contributes[Exporter] key \"otlp\" otlp = Otlp.make()\n}\n")
  assertEqualInt(diagCount(pr), 0, "key: parses clean")
  assertEqual(firstContribForm(pr), "key:otlp", "key: form and key")
  assertEqual(firstContribName(pr), "otlp", "key: entry name")
}

test "each and key followed by = are entry names, not markers" {
  val prEach = parse("package P\nwire W {\n  contributes[Mw] each = make()\n}\n")
  assertEqualInt(diagCount(prEach), 0, "entry named each: parses clean")
  assertEqual(firstContribForm(prEach), "single", "entry named each: single form")
  assertEqual(firstContribName(prEach), "each", "entry named each: name")
  val prKey = parse("package P\nwire W {\n  contributes[Mw] key \"k\" key = make()\n}\n")
  assertEqualInt(diagCount(prKey), 0, "keyed entry named key: parses clean")
  assertEqual(firstContribForm(prKey), "key:k", "keyed entry named key: form")
  assertEqual(firstContribName(prKey), "key", "keyed entry named key: name")
}

test "a contributes key that is not a plain string literal is P0348" {
  val prIdent = parse("package P\nwire W {\n  contributes[Mw] key otlp a = make()\n}\n")
  assertTrue(hasDiagCode(prIdent, "P0348"), "identifier key: P0348")
  val prInterp = parse("package P\nwire W {\n  contributes[Mw] key \"a\${n}\" a = make()\n}\n")
  assertTrue(hasDiagCode(prInterp, "P0348"), "interpolated key: P0348")
  assertEqual(firstContribName(prInterp), "a", "interpolated key: the entry still parses")
}

test "combining each and key in one contributes entry is P0349" {
  val prA = parse("package P\nwire W {\n  contributes[Mw] each key \"k\" a = make()\n}\n")
  assertTrue(hasDiagCode(prA, "P0349"), "each then key: P0349")
  val prB = parse("package P\nwire W {\n  contributes[Mw] key \"k\" each a = make()\n}\n")
  assertTrue(hasDiagCode(prB, "P0349"), "key then each: P0349")
  assertEqual(firstContribForm(prB), "key:k", "key then each: the first marker is kept")
}

test "include with alias and every adjustment form parses" {
  val pr = parse(
    "package P\nwire W {\n  include Web.ServerModule as Core {\n    @provided config: appCfg\n" +
      "    Files { root = \"./x\" }\n" +
      "    cors = custom()\n" +
      "    remove logging\n" +
      "    reorder cors wraps: auth\n" +
      "  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "include: parses clean")
  match firstWireMembers(pr)[0] {
    case WMInclude(path, aliasName, adjustments, hasBody, _) -> {
      assertEqualInt(path.segments.count, 2, "include: template path")
      match aliasName {
        case Some(a) -> assertEqual(a, "Core", "include: alias captured")
        case None -> assertTrue(false, "include: alias present")
      }
      assertTrue(hasBody, "include: body flag set")
      assertEqualInt(adjustments.count, 5, "include: five adjustments")
      match adjustments[0] {
        case IAProvided(n, _, _) -> assertEqual(n, "config", "include: @provided mapping name")
        case _ -> assertTrue(false, "include: adj 0 is @provided")
      }
      match adjustments[1] {
        case IAConfigOverride(n, fields, _) -> {
          assertEqual(n, "Files", "include: config override target")
          assertEqualInt(fields.count, 1, "include: one override field")
        }
        case _ -> assertTrue(false, "include: adj 1 is config override")
      }
      match adjustments[2] {
        case IAReplace(n, _, _) -> assertEqual(n, "cors", "include: replace target")
        case _ -> assertTrue(false, "include: adj 2 is replace")
      }
      match adjustments[3] {
        case IARemove(n, _) -> assertEqual(n, "logging", "include: remove target")
        case _ -> assertTrue(false, "include: adj 3 is remove")
      }
      match adjustments[4] {
        case IAReorder(n, ordering, _) -> {
          assertEqual(n, "cors", "include: reorder target")
          assertEqualInt(ordering.count, 1, "include: reorder clause")
        }
        case _ -> assertTrue(false, "include: adj 4 is reorder")
      }
    }
    case _ -> assertTrue(false, "include: member is WMInclude")
  }
}

test "include without body keeps hasBody false" {
  val pr = parse("package P\nwire W {\n  include Web.ServerModule\n  expose router\n}\n")
  assertEqualInt(diagCount(pr), 0, "bare include: parses clean")
  match firstWireMembers(pr)[0] {
    case WMInclude(_, aliasName, adjustments, hasBody, _) -> {
      match aliasName {
        case Some(_) -> assertTrue(false, "bare include: no alias")
        case None -> assertTrue(true, "bare include: alias None")
      }
      assertEqualInt(adjustments.count, 0, "bare include: no adjustments")
      assertTrue(not hasBody, "bare include: hasBody false")
    }
    case _ -> assertTrue(false, "bare include: member is WMInclude")
  }
}

test "overridable list and wire-body config-from parse" {
  val pr = parse(
    "package P\npub wire T {\n  overridable cors, Files\n  config Files from Web.StaticFiles {\n    root: String = \"./m\"\n  }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "overridable/config-inst: parses clean")
  val ms = firstWireMembers(pr)
  match ms[0] {
    case WMOverridable(names, _) -> {
      assertEqualInt(names.count, 2, "overridable: two names")
      assertEqual(names[0], "cors", "overridable: first name")
    }
    case _ -> assertTrue(false, "overridable: member 0 is WMOverridable")
  }
  match ms[1] {
    case WMConfigInst(cd, _) -> assertEqual(cd.name, "Files", "config-inst: local name")
    case _ -> assertTrue(false, "config-inst: member 1 is WMConfigInst")
  }
}

test "wire-body config without from is P0343" {
  val pr = parse("package P\nwire W {\n  config Files {\n    root: String = \"./m\"\n  }\n}\n")
  var saw = false
  var i = 0
  while i < pr.diagnostics.count {
    if pr.diagnostics[i].code == "P0343" {
      saw = true
    }
    i = i + 1
  }
  assertTrue(saw, "wire-body config without from raises P0343")
}

// #6839: the legacy `generic[...]` keyword spelling is grammar-scoped
// (docs/grammar.ebnf §5.1) to the prefix (head-modifier) position only —
// `generic[T] record Foo { ... }`, not the suffix (after-name) position
// `record Foo generic[T] { ... }`. `parseGenericParamsOpt`'s 11 suffix
// call sites now pass `allowLegacyKw = false` and reject `KwGeneric`
// with P0096 instead of silently accepting the reordered spelling (which
// used to reach the formatter as `legacyPrefixForm = true` and either
// get silently reordered to prefix position, or — for `extern type`,
// which has no legacy-prefix rendering path — dropped the generic
// parameter list entirely).
test "suffix-position 'generic[T]' after a record name is rejected as P0096" {
  val pr = parse("package P\nrecord Foo generic[T] {\n  value: T\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after record name is rejected")
}

test "suffix-position 'generic[T]' after a function name is rejected as P0096" {
  val pr = parse("package P\nfunc identity generic[T](x: T): T {\n  x\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after func name is rejected")
}

// `extern type` is explicitly excluded from the grammar's legacy-prefix
// supported-kinds list (it has no head-modifier position to put
// `generic[...]` before), so the suffix position is its ONLY generics
// syntax — confirm the bare-bracket form still parses clean here and the
// legacy spelling is rejected rather than silently eating the generic
// parameter list.
test "suffix-position 'generic[T]' after an extern type name is rejected as P0096" {
  val pr = parse("package P\nextern type Foo generic[T] = \"System.Collections.Generic.List\"\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after extern type name is rejected")
  val clean = parse("package P\nextern type Foo[T] = \"System.Collections.Generic.List\"\n")
  assertTrue(not hasDiagCode(clean, "P0096"), "P0096: bare-bracket extern type generics still parse clean")
}

// The remaining 8 of the 11 suffix call sites (review suggestion on
// #6861): union, opaque type, interface, impl, protected type, type
// alias, distinct type, and the nested-impl (`impl T { satisfies ... }`)
// form. Each is a one-line mechanical change to `allowLegacyKw = false`
// at its own call site, but exercised independently so a stray
// typo'd `true`/`false` at any one of them would be caught.
test "suffix-position 'generic[T]' after a union name is rejected as P0096" {
  val pr = parse("package P\nunion Foo generic[T] {\n  case A(value: T)\n  case B\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after union name is rejected")
}

test "suffix-position 'generic[T]' after an opaque type name is rejected as P0096" {
  val pr = parse("package P\nopaque type Foo generic[T] {\n  value: T\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after opaque type name is rejected")
}

test "suffix-position 'generic[T]' after an interface name is rejected as P0096" {
  val pr = parse("package P\ninterface Foo generic[T] {\n  func get(): T\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after interface name is rejected")
}

test "suffix-position 'generic[T]' after a flat 'impl ... for ...' is rejected as P0096" {
  val pr = parse(
    "package P\ninterface Shape {\n  func area(): Int\n}\nrecord Box {\n  value: Int\n}\n" +
      "impl generic[T] Shape for Box {\n  func area(): Int {\n    0\n  }\n}\n"
  )
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after 'impl' (flat form) is rejected")
}

test "suffix-position 'generic[T]' after a nested 'impl T { satisfies ... }' is rejected as P0096" {
  val pr = parse(
    "package P\ninterface Shape {\n  func area(): Int\n}\nrecord Box {\n  value: Int\n}\n" +
      "impl generic[T] Box {\n  satisfies Shape {\n    func area(): Int {\n      0\n    }\n  }\n}\n"
  )
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after 'impl' (nested-satisfies form) is rejected")
}

test "suffix-position 'generic[T]' after a protected type name is rejected as P0096" {
  val pr = parse("package P\nprotected type Foo generic[T] {\n  var value: T\n}\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after protected type name is rejected")
}

test "suffix-position 'generic[T]' after a type alias name is rejected as P0096" {
  val pr = parse("package P\nalias Foo generic[T] = List[T]\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after type alias name is rejected")
}

test "suffix-position 'generic[T]' after a distinct type name is rejected as P0096" {
  val pr = parse("package P\ntype Foo generic[T] = List[T]\n")
  assertTrue(hasDiagCode(pr, "P0096"), "P0096: suffix generic[T] after distinct type name is rejected")
}

// The prefix (head-modifier) position must be unaffected by the suffix
// tightening — `allowLegacyKw = true` there.
test "prefix-position 'generic[T]' before a record declaration still parses clean" {
  val pr = parse("package P\ngeneric[T] record Foo {\n  value: T\n}\n")
  assertTrue(not hasDiagCode(pr, "P0096"), "P0096: prefix generic[T] before record is unaffected")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5572: a parenthesized expression opening the NEXT line is a new statement,
// not the argument list of the previous line's value.  The lexer never inserts
// statement ends inside braces (bracket-depth gate), so `val cp = toInt(c)`
// followed by `(cp >= 48 and cp <= 57) or …` silently parsed as the call
// `toInt(c)(…)` — `cp` was then unknown (T0020) and the JVM bundled-stdlib
// compile surfaced it as `error[J002] reference 'cp' resolves to no local`.
// The postfix `(` / `[` forms are now line-gated (`postfixOnSameLine`), the
// same family as the #1943 brace-`if` statement-glue rule above.
// ─────────────────────────────────────────────────────────────────────────────
test "newline before ( starts a new statement, not call args" {
  val pr = parse(
    "package P\nfunc f(cp: in Int): Bool {\n  val unused = g(cp)\n  (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 70)\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "paren-stmt: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "paren-stmt: binding + paren tail are two statements")
}

test "same-line ( is still a call" {
  val pr = parse("package P\nfunc f(): Int {\n  g(1)\n}\n")
  assertEqualInt(diagCount(pr), 0, "same-line call: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 1, "same-line call: one statement")
}

test "multi-line call argument list still parses as one call" {
  val pr = parse("package P\nfunc f(): Int {\n  g(\n    1,\n    2\n  )\n}\n")
  assertEqualInt(diagCount(pr), 0, "multi-line args: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 1, "multi-line args: one statement")
}

test "newline before [ starts a new statement, not an index" {
  val pr = parse("package P\nfunc f(): Int {\n  val xs = mk()\n  [1, 2].length\n}\n")
  assertEqualInt(diagCount(pr), 0, "bracket-stmt: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "bracket-stmt: binding + list tail are two statements")
}

test "dot-chain continuation across a newline still extends the expression" {
  val pr = parse("package P\nfunc f(): Int {\n  builder\n    .stepOne()\n    .stepTwo(1)\n}\n")
  assertEqualInt(diagCount(pr), 0, "dot-chain: no diagnostics")
  assertEqualInt(firstFuncBodyStmtCount(pr), 1, "dot-chain: one statement")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5574: a `///` doc comment before a non-first entry/func member in a
// protected type body used to cascade into P0201/P0075/P0202 — the member
// dispatch (`parseProtectedMember`) matched on the raw next token, so a
// leading doc comment (not a keyword) always fell through to the field
// parser, which then tried to read `entry`/`func` as a field name.
// ─────────────────────────────────────────────────────────────────────────────
func firstItemAsProtected(pr: in ParseResult): ProtectedTypeDecl {
  if pr.file.items.count == 0 {
    panic("no items")
  }
  match pr.file.items[0].kind {
    case IProtected(decl) -> decl
    case _ -> panic("first item is not a protected type")
  }
}

func protectedMemberKindName(pm: in ProtectedMember): String {
  match pm {
    case PMField(_) -> "field"
    case PMInvariant(_) -> "invariant"
    case PMEntry(_) -> "entry"
    case PMFunc(_) -> "func"
  }
}

func protectedMemberDocCount(pm: in ProtectedMember): Int {
  match pm {
    case PMField(pf) -> {
      match pf {
        case PFVar(_, _, _, docs, _, _) -> docs.count
        case PFLet(_, _, _, docs, _, _) -> docs.count
        case PFImmutable(fd) -> fd.docComments.count
      }
    }
    case PMEntry(ed) -> ed.docComments.count
    case PMFunc(fn) -> fn.docComments.count
    case PMInvariant(_) -> 0
  }
}

func protectedMemberName(pm: in ProtectedMember): String {
  match pm {
    case PMField(pf) -> {
      match pf {
        case PFVar(n, _, _, _, _, _) -> n
        case PFLet(n, _, _, _, _, _) -> n
        case PFImmutable(fd) -> fd.name
      }
    }
    case PMEntry(ed) -> ed.name
    case PMFunc(fn) -> fn.name
    case PMInvariant(_) -> "<invariant>"
  }
}

// #5815: a leading `@annotation` before a protected-type member has the
// same dispatch-blinding gap `///` doc comments did before #5574 — these
// mirror protectedMemberDocCount/protectedMemberName above, but for the
// annotation list.
func protectedMemberAnnCount(pm: in ProtectedMember): Int {
  match pm {
    case PMField(pf) -> {
      match pf {
        case PFVar(_, _, _, _, anns, _) -> anns.count
        case PFLet(_, _, _, _, anns, _) -> anns.count
        case PFImmutable(fd) -> fd.annotations.count
      }
    }
    case PMEntry(ed) -> ed.annotations.count
    case PMFunc(fn) -> fn.annotations.count
    case PMInvariant(_) -> 0
  }
}

func protectedMemberFirstAnnName(pm: in ProtectedMember): String {
  match pm {
    case PMField(pf) -> {
      match pf {
        case PFVar(_, _, _, _, anns, _) -> if anns.count > 0 { modulePathJoin(anns[0].name.segments) } else { "<none>" }
        case PFLet(_, _, _, _, anns, _) -> if anns.count > 0 { modulePathJoin(anns[0].name.segments) } else { "<none>" }
        case PFImmutable(fd) -> if fd.annotations.count > 0 {
          modulePathJoin(fd.annotations[0].name.segments)
        } else {
          "<none>"
        }
      }
    }
    case PMEntry(ed) -> if ed.annotations.count > 0 {
      modulePathJoin(ed.annotations[0].name.segments)
    } else {
      "<none>"
    }
    case PMFunc(fn) -> if fn.annotations.count > 0 { modulePathJoin(fn.annotations[0].name.segments) } else { "<none>" }
    case PMInvariant(_) -> "<none>"
  }
}

test "protected type doc before second entry (#5574)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" +
    "  /// works fine here (first member position is OK)\n" +
    "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  /// this one breaks the parse (change /// to // and it parses)\n" +
    "  entry count(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "doc-before-2nd-entry: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "doc-before-2nd-entry: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "entry", "doc-before-2nd-entry: third member is an entry")
  assertEqual(protectedMemberName(decl.members[2]), "count", "doc-before-2nd-entry: third member is count")
  assertEqualInt(protectedMemberDocCount(decl.members[2]), 1, "doc-before-2nd-entry: doc attached to count()")
}

test "protected type doc before non-first func member" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  /// helper\n" +
    "  func peek(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "doc-before-func: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "doc-before-func: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "func", "doc-before-func: third member is a func")
  assertEqual(protectedMemberName(decl.members[2]), "peek", "doc-before-func: third member is peek")
  assertEqualInt(protectedMemberDocCount(decl.members[2]), 1, "doc-before-func: doc attached to peek()")
}

test "protected type doc before non-first pub entry" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  /// public accessor\n" +
    "  pub entry count(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "doc-before-pub-entry: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "doc-before-pub-entry: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "entry", "doc-before-pub-entry: third member is an entry")
  assertEqual(protectedMemberName(decl.members[2]), "count", "doc-before-pub-entry: third member is count")
  assertEqualInt(protectedMemberDocCount(decl.members[2]), 1, "doc-before-pub-entry: doc attached to count()")
}

test "protected type doc before non-first var field" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  /// running total\n" +
    "  var total: Int = 0\n" +
    "\n" +
    "  entry push(): Unit { n = n + 1 }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "doc-before-var-field: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "doc-before-var-field: three members")
  assertEqual(protectedMemberKindName(decl.members[1]), "field", "doc-before-var-field: second member is a field")
  assertEqual(protectedMemberName(decl.members[1]), "total", "doc-before-var-field: field name is total")
  assertEqualInt(protectedMemberDocCount(decl.members[1]), 1, "doc-before-var-field: doc attached to total field")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5815: same dispatch-blinding bug class as #5574 above, but for a leading
// `@annotation` instead of a `///` doc comment.  Before the fix, `@something`
// before a protected-type member (entry/func/pub entry/var field, at any
// position) was never skipped by the member-dispatch lookahead, so it fell
// through to the field-parser catch-all and cascaded into P0240-class
// diagnostics instead of attaching to the member that actually follows it.
// ─────────────────────────────────────────────────────────────────────────────
test "protected type annotation before non-first entry (#5815)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  @something\n" +
    "  entry count(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ann-before-2nd-entry: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "ann-before-2nd-entry: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "entry", "ann-before-2nd-entry: third member is an entry")
  assertEqual(protectedMemberName(decl.members[2]), "count", "ann-before-2nd-entry: third member is count")
  assertEqualInt(protectedMemberAnnCount(decl.members[2]), 1, "ann-before-2nd-entry: annotation attached to count()")
  assertEqual(
    protectedMemberFirstAnnName(decl.members[2]),
    "something",
    "ann-before-2nd-entry: annotation name is something"
  )
}

test "contextual keywords are accepted as member names after a dot (#8310)" {
  val src = "package P\n" + "func f(c: in Outer): String {\n" + "  c.entry.name\n" + "}\n" +
    "func g(c: in Outer): Int {\n" +
    "  c.when + c.invariant + c.result + c.type + c.record\n" +
    "}\n"
  assertEqualInt(diagCount(parse(src)), 0, "entry, when, invariant, result, type and record read as members")
  val bad = parse("package P\nfunc f(c: in Outer): Int {\n  c.if\n}\n")
  assertTrue(diagCount(bad) > 0, "a reserved word at member position is still a parse error")
}

test "protected type annotation before non-first func member (#5815)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  @something\n" +
    "  func peek(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ann-before-func: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "ann-before-func: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "func", "ann-before-func: third member is a func")
  assertEqual(protectedMemberName(decl.members[2]), "peek", "ann-before-func: third member is peek")
  assertEqualInt(protectedMemberAnnCount(decl.members[2]), 1, "ann-before-func: annotation attached to peek()")
  assertEqual(
    protectedMemberFirstAnnName(decl.members[2]),
    "something",
    "ann-before-func: annotation name is something"
  )
}

test "protected type annotation before non-first pub entry (#5815)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  entry push(): Unit { n = n + 1 }\n" +
    "\n" +
    "  @something\n" +
    "  pub entry count(): Int { n }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ann-before-pub-entry: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "ann-before-pub-entry: three members")
  assertEqual(protectedMemberKindName(decl.members[2]), "entry", "ann-before-pub-entry: third member is an entry")
  assertEqual(protectedMemberName(decl.members[2]), "count", "ann-before-pub-entry: third member is count")
  assertEqualInt(protectedMemberAnnCount(decl.members[2]), 1, "ann-before-pub-entry: annotation attached to count()")
  assertEqual(
    protectedMemberFirstAnnName(decl.members[2]),
    "something",
    "ann-before-pub-entry: annotation name is something"
  )
}

test "protected type annotation before non-first var field (#5815)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  @something\n" +
    "  var total: Int = 0\n" +
    "\n" +
    "  entry push(): Unit { n = n + 1 }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ann-before-var-field: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "ann-before-var-field: three members")
  assertEqual(protectedMemberKindName(decl.members[1]), "field", "ann-before-var-field: second member is a field")
  assertEqual(protectedMemberName(decl.members[1]), "total", "ann-before-var-field: field name is total")
  assertEqualInt(
    protectedMemberAnnCount(decl.members[1]),
    1,
    "ann-before-var-field: annotation attached to total field"
  )
  assertEqual(
    protectedMemberFirstAnnName(decl.members[1]),
    "something",
    "ann-before-var-field: annotation name is something"
  )
}

test "protected type annotation before non-first let field (#5839)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  @frozen\n" + "  let cap: Int = 64\n" +
    "\n" +
    "  entry push(): Unit { n = n + 1 }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ann-before-let-field: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 3, "ann-before-let-field: three members")
  assertEqual(protectedMemberKindName(decl.members[1]), "field", "ann-before-let-field: second member is a field")
  assertEqual(protectedMemberName(decl.members[1]), "cap", "ann-before-let-field: field name is cap")
  assertEqualInt(protectedMemberAnnCount(decl.members[1]), 1, "ann-before-let-field: annotation attached to cap field")
  assertEqual(protectedMemberFirstAnnName(decl.members[1]), "frozen", "ann-before-let-field: annotation name is frozen")
}

test "protected type stacked annotations before non-first entry (#5839)" {
  val src = "package P\n" + "protected type Buf {\n" + "  var n: Int\n" + "\n" + "  @inline_template\n" +
    "  @cfg(feature = \"fast\")\n" +
    "  entry bump(): Unit { n = n + 1 }\n" +
    "}\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "stacked-anns-entry: no diagnostics")
  val decl = firstItemAsProtected(pr)
  assertEqualInt(decl.members.count, 2, "stacked-anns-entry: two members")
  assertEqual(protectedMemberKindName(decl.members[1]), "entry", "stacked-anns-entry: second member is an entry")
  assertEqualInt(protectedMemberAnnCount(decl.members[1]), 2, "stacked-anns-entry: both stacked annotations attached")
  assertEqual(
    protectedMemberFirstAnnName(decl.members[1]),
    "inline_template",
    "stacked-anns-entry: first annotation name"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #5754: dedicated coverage for the #5735 result-as-identifier parser fix.
// Bare `result` outside a contract clause must parse as an ordinary
// identifier (`EPath`); `result` inside `requires:`/`ensures:`/`when:`
// must still resolve to the reserved `EResult` node.
// ─────────────────────────────────────────────────────────────────────────────
func exprKindName(e: in Expr): String {
  match e.kind {
    case EPath(_) -> "path"
    case EResult -> "result"
    case ESelf -> "self"
    case _ -> "other"
  }
}

// The Nth statement's expression kind in the first item's function-body
// block (mirrors firstFuncBodyStmtCount's shape conventions).
func firstFuncBodyStmtExprKind(pr: in ParseResult, idx: in Int): String {
  if pr.file.items.count == 0 {
    return "<none>"
  }
  match pr.file.items[0].kind {
    case IFunc(fd) -> {
      match fd.body {
        case Some(b) -> {
          match b {
            case FBBlock(blk) -> {
              if idx < 0 or idx >= blk.statements.count {
                "<none>"
              } else {
                match blk.statements[idx].kind {
                  case SExpr(e) -> exprKindName(e)
                  case _ -> "<not-expr-stmt>"
                }
              }
            }
            case FBExpr(e) -> exprKindName(e)
          }
        }
        case None -> "<none>"
      }
    }
    case _ -> "<none>"
  }
}

// `ensures: result > 0` parses to `EBinop(op, EResult, ELiteral(0))` — peel
// off the comparison to classify the `result` operand itself.
func unwrapEnsuresOperand(e: in Expr): Expr {
  match e.kind {
    case EBinop(_, lhs, _) -> lhs
    case _ -> e
  }
}

// The expr kind of the first item's first `ensures:` contract clause's
// `result` operand.
func firstFuncFirstEnsuresExprKind(pr: in ParseResult): String {
  if pr.file.items.count == 0 {
    return "<none>"
  }
  match pr.file.items[0].kind {
    case IFunc(fd) -> {
      var i = 0
      var found = "<none>"
      var stop = false
      while i < fd.contracts.count and not stop {
        match fd.contracts[i] {
          case CCEnsures(e, _) -> {
            found = exprKindName(unwrapEnsuresOperand(e))
            stop = true
          }
          case _ -> {
          }
        }
        i = i + 1
      }
      found
    }
    case _ -> "<none>"
  }
}

test "bare result outside contract clause parses as ordinary identifier (#5754)" {
  val pr = parse("package P\nfunc f(): Int {\n  val result: Int = 5\n  result\n}\n")
  assertEqualInt(diagCount(pr), 0, "bare-result: no diagnostics")
  assertEqual(
    firstFuncBodyStmtExprKind(pr, 1),
    "path",
    "bare-result: trailing 'result' reference is EPath, not EResult"
  )
}

test "result inside ensures clause still resolves to EResult (#5754)" {
  val src = "package P\nfunc f(): Int\n  ensures: result > 0\n  { 5 }\n"
  val pr = parse(src)
  assertEqualInt(diagCount(pr), 0, "ensures-result: no diagnostics")
  assertEqual(firstFuncFirstEnsuresExprKind(pr), "result", "ensures-result: bare 'result' inside ensures: is EResult")
}

// #6118: `result` (a contextual keyword) as a union case field NAME.
// `parseUnionField` used to match only `TIdent` for the "is this a named
// field?" lookahead, so `result:` fell to the positional-field arm and tried
// (and failed) to parse `result` itself as a type expression — `case
// Bar(result: Int)` produced a P0050 cascade.  Fixed by routing through the
// same `tryEatIdentOrContextual` helper `parseFieldDecl` (record fields)
// already uses.
func firstUnionFirstCaseFirstFieldName(pr: in ParseResult): String {
  if pr.file.items.count == 0 {
    return "<none>"
  }
  match pr.file.items[0].kind {
    case IUnion(decl) -> {
      if decl.cases.count == 0 {
        return "<no-case>"
      }
      val c = decl.cases[0]
      if c.fields.count == 0 {
        return "<no-field>"
      }
      match c.fields[0] {
        case UFNamed(name, _, _) -> name
        case UFPos(_, _) -> "<positional>"
      }
    }
    case _ -> "<not-union>"
  }
}

test "union case field named 'result' parses as a named field (#6118)" {
  val pr = parse("package P\npub union U {\n  case Bar(result: Int)\n}\n")
  assertEqualInt(diagCount(pr), 0, "union-field-result: no diagnostics")
  assertEqual(
    firstUnionFirstCaseFirstFieldName(pr),
    "result",
    "union-field-result: field name resolves to 'result', not a failed positional-type parse"
  )
}

test "record field named 'result' still parses (no regression, #6118)" {
  val pr = parse("package P\npub record R {\n  result: Int\n}\n")
  assertEqualInt(diagCount(pr), 0, "record-field-result: no diagnostics")
}

// `RangeBound.RBHalfOpen.bareDotDot` (#2280 / #6828) — a direct AST-shape
// assertion pinning the parser contract independently of `Lyric.Fmt`'s
// round-trip coverage (review suggestion on #6828: today the field is
// only exercised indirectly via the formatter). Navigate: items[0] ->
// IFunc -> body -> FBBlock -> statements[0] -> SFor -> iter -> ERange.
func forLoopBareDotDot(pr: in ParseResult): Bool {
  match pr.file.items[0].kind {
    case IFunc(decl) -> match decl.body {
      case Some(FBBlock(block)) -> match block.statements[0].kind {
        case SFor(_, _, iter, _) -> match iter.kind {
          case ERange(RBHalfOpen(_, _, bareDotDot)) -> bareDotDot
          case _ -> false
        }
        case _ -> false
      }
      case _ -> false
    }
    case _ -> false
  }
}

test "parsed AST: bare '..' for-loop range sets RBHalfOpen.bareDotDot = true (#6828)" {
  val pr = parse("package P\nfunc f(): Unit {\n  for i in 0 .. 10 {\n  }\n}\n")
  assertEqualInt(diagCount(pr), 0, "bareDotDot AST (bare ..): no diagnostics")
  assertTrue(forLoopBareDotDot(pr), "bareDotDot AST: bare '..' sets RBHalfOpen.bareDotDot = true")
}

test "parsed AST: explicit '..<' for-loop range sets RBHalfOpen.bareDotDot = false (#6828)" {
  val pr = parse("package P\nfunc f(): Unit {\n  for i in 0 ..< 10 {\n  }\n}\n")
  assertEqualInt(diagCount(pr), 0, "bareDotDot AST (..<): no diagnostics")
  assertTrue(not forLoopBareDotDot(pr), "bareDotDot AST: explicit '..<' sets RBHalfOpen.bareDotDot = false")
}

// A record method takes leading annotations like an impl method (#7383), and
// an annotated field still parses as a field.
func recordMethodAnnotationNames(pr: in ParseResult, method: in String): List[String] {
  val names: List[String] = newList()
  if pr.file.items.count == 0 {
    return names
  }
  match pr.file.items[0].kind {
    case IRecord(decl) -> {
      var i = 0
      while i < decl.members.count {
        match decl.members[i] {
          case RMFunc(fn) -> {
            if fn.name == method {
              var j = 0
              while j < fn.annotations.count {
                names.add(modulePathJoin(fn.annotations[j].name.segments))
                j = j + 1
              }
            }
          }
          case _ -> ()
        }
        i = i + 1
      }
    }
    case _ -> ()
  }
  names
}

test "a record method takes leading annotations (#7383)" {
  val pr = parse(
    "package P\nrecord Money {\n  @hidden\n  amount: Int\n  @pure\n  func isPositive(self: in Money): Bool { self.amount > 0 }\n  @pure @inline async func later(self: in Money): Int { self.amount }\n  func plain(self: in Money): Int { 1 }\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "parses cleanly")
  val a = recordMethodAnnotationNames(pr, "isPositive")
  assertEqualInt(a.count, 1, "isPositive has one annotation")
  assertEqual(a[0], "pure", "isPositive is @pure")
  assertEqualInt(recordMethodAnnotationNames(pr, "later").count, 2, "two annotations before async func")
  assertEqualInt(recordMethodAnnotationNames(pr, "plain").count, 0, "an unannotated method has none")
}

// The one place the set of stringifying builtins is asserted (#7861): the type
// checker and the former AST monomorphiser both consult `isStringifyingBuiltin`, so adding a
// name here and there keeps unsigned arguments stringified unsigned.
test "isStringifyingBuiltin is exactly the stringifying builtins (#7861)" {
  val yes = ["println", "print", "toString", "format1", "format2", "format3", "format4"]
  for n in yes {
    assertTrue(isStringifyingBuiltin(n), n + " stringifies its arguments")
  }
  val no = ["panic", "assert", "default", "hashCode", "expect", "format", "format5", "printf", "Println", ""]
  for n in no {
    assertFalse(isStringifyingBuiltin(n), n + " does not stringify its arguments")
  }
}

func exprBodyOf(src: in String): Option[Expr] {
  val pr = parse("package P\nfunc f(): Int = " + src + "\n")
  if diagCount(pr) != 0 or pr.file.items.count == 0 {
    return None
  }
  match pr.file.items[0].kind {
    case IFunc(fd) -> match fd.body {
      case Some(b) -> match b { case FBExpr(e) -> Some(value = e); case FBBlock(_) -> None }
      case None -> None
    }
    case _ -> None
  }
}

func spellsUnsignedSrc(src: in String): Bool {
  match exprBodyOf(src) {
    case Some(e) -> spellsUnsigned(e)
    case None -> {
      assertTrue(false, "parses: " + src)
      false
    }
  }
}

test "spellsUnsigned recognises only an explicitly unsigned spelling (#7861)" {
  assertTrue(spellsUnsignedSrc("5u32"), "u32 literal")
  assertTrue(spellsUnsignedSrc("5u64"), "u64 literal")
  assertTrue(spellsUnsignedSrc("x.toUInt()"), ".toUInt()")
  assertTrue(spellsUnsignedSrc("x.y.toULong()"), ".toULong()")
  assertTrue(spellsUnsignedSrc("(x.toUInt())"), "parenthesised .toUInt()")
  assertTrue(spellsUnsignedSrc("((7u64))"), "nested parens around a u64 literal")
  assertFalse(spellsUnsignedSrc("5"), "unsuffixed literal")
  assertFalse(spellsUnsignedSrc("5i64"), "i64 literal")
  assertFalse(spellsUnsignedSrc("x"), "bare name")
  assertFalse(spellsUnsignedSrc("x.toUInt(1)"), ".toUInt with an argument")
  assertFalse(spellsUnsignedSrc("x.toLong()"), "signed conversion")
  assertFalse(spellsUnsignedSrc("toUInt()"), "free function call")
  assertFalse(spellsUnsignedSrc("x.toUInt() + 1"), "arithmetic on an unsigned spelling")
}

// docs/65 §11.4 (D138 Q-UI-004): an invariant may carry a same-line
// @message("..."), the wording a form generator reports when it fails.
func firstRecordInvariants(pr: in ParseResult): List[InvariantClause] {
  val invs: List[InvariantClause] = newList()
  for item in pr.file.items {
    match item.kind {
      case IRecord(d) -> {
        for m in d.members {
          match m {
            case RMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  invs
}

test "an invariant's same-line @message is recorded" {
  val pr = parse(
    "package P\nrecord R {\n  name: String\n  invariant: name.length > 0 @message(\"Name is required\")\n  @label(\"Age\") age: Int\n  invariant: age >= 0\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "parses cleanly")
  val invs = firstRecordInvariants(pr)
  assertEqualInt(invs.count, 2, "two invariants")
  assertEqual(unwrapOr(invs[0].message, ""), "Name is required", "the message")
  assertTrue(invs[1].message.isNone, "no message on the second; the next line's @label belongs to the field")
}

test "a reserved compiler annotation in source is P0346 (#8264)" {
  val resolved = parse(
    "package P\nrecord R {\n  n: Int\n  @__lyric_self_resolved\n  func get(): Int {\n    n\n  }\n}\n"
  )
  assertTrue(hasDiagCode(resolved, "P0346"), "@__lyric_self_resolved")
  val inherited = parse("package P\nimpl I for R {\n  @__lyric_inherited_default\n  func f(): Int = 1\n}\n")
  assertTrue(hasDiagCode(inherited, "P0346"), "@__lyric_inherited_default")
  val clauses = parse("package P\nprotected type T {\n  @__lyric_inherited_clauses(1)\n  entry e(): Unit {\n  }\n}\n")
  assertTrue(hasDiagCode(clauses, "P0346"), "@__lyric_inherited_clauses(1)")
  val ordinary = parse("package P\n@pure\nfunc f(): Int = 1\n")
  assertTrue(not hasDiagCode(ordinary, "P0346"), "an ordinary annotation")
}

test "an aspect matcher naming a reserved compiler annotation is P0346 (#8264)" {
  val reserved = parse(
    "package P\naspect Log {\n  matches: annotated: @__lyric_self_resolved\n  around(call) {\n    call.proceed()\n  }\n}\n"
  )
  assertTrue(hasDiagCode(reserved, "P0346"), "annotated: @__lyric_self_resolved")
  val ordinary = parse(
    "package P\naspect Log {\n  matches: annotated: @traced\n  around(call) {\n    call.proceed()\n  }\n}\n"
  )
  assertTrue(not hasDiagCode(ordinary, "P0346"), "annotated: @traced")
  assertEqualInt(diagCount(ordinary), 0, "the ordinary aspect parses cleanly")
}

test "anything but one @message string after an invariant is P0345" {
  val other = parse("package P\nrecord R {\n  x: Int\n  invariant: x > 0 @label(\"X\")\n}\n")
  assertTrue(hasDiagCode(other, "P0345"), "another annotation")
  val twice = parse("package P\nrecord R {\n  x: Int\n  invariant: x > 0 @message(\"a\") @message(\"b\")\n}\n")
  assertTrue(hasDiagCode(twice, "P0345"), "two messages")
  val notString = parse("package P\nrecord R {\n  x: Int\n  invariant: x > 0 @message(3)\n}\n")
  assertTrue(hasDiagCode(notString, "P0345"), "a non-string message")
}

test "foreign record parses as a record with the foreign flag" {
  val pr = parse("package P\nforeign record Desc {\n  w: Int\n  h: Int\n}\n")
  assertEqualInt(diagCount(pr), 0, "no diagnostics")
  assertEqualInt(itemCount(pr), 1, "one item")
  match pr.file.items[0].kind {
    case IRecord(decl) -> {
      assertTrue(decl.isForeign, "isForeign")
      assertEqual(decl.name, "Desc", "name")
    }
    case _ -> assertTrue(false, "an IRecord item")
  }
  val plain = parse("package P\nrecord Desc {\n  w: Int\n}\n")
  match plain.file.items[0].kind {
    case IRecord(decl) -> assertTrue(not decl.isForeign, "an ordinary record is not foreign")
    case _ -> assertTrue(false, "an IRecord item")
  }
  val ident = parse("package P\nfunc f(): Int {\n  val foreign = 1\n  foreign\n}\n")
  assertEqualInt(diagCount(ident), 0, "foreign stays an ordinary identifier elsewhere")
}

test "ref record parses as a record with the ref flag (D222)" {
  val pr = parse("package P\npub ref record Counter {\n  var n: Int\n}\n")
  assertEqualInt(diagCount(pr), 0, "no diagnostics")
  match pr.file.items[0].kind {
    case IRecord(decl) -> {
      assertTrue(decl.isRef, "isRef")
      assertEqual(decl.name, "Counter", "name")
    }
    case _ -> assertTrue(false, "an IRecord item")
  }
  val plain = parse("package P\nrecord Counter {\n  var n: Int\n}\n")
  match plain.file.items[0].kind {
    case IRecord(decl) -> assertTrue(not decl.isRef, "an ordinary record is not ref")
    case _ -> assertTrue(false, "an IRecord item")
  }
  val ident = parse("package P\nfunc f(): Int {\n  val ref = 1\n  ref\n}\n")
  assertEqualInt(diagCount(ident), 0, "ref stays an ordinary identifier elsewhere")
}

// docs/70 §4.1: each file of a package is parsed on its own, positions name
// their file, lines restart per file and offsets stay unique across the
// package.
test "the files of a package parse with their own file ids, lines and offset bases" {
  val first = "package P\nfunc a(): Int = 1\n"
  val second = "package P\n\nfunc b(): Int = 2\n"
  val one = parseFile(first, 0, 0)
  val two = parseFile(second, 1, first.length)
  assertEqualInt(diagCount(one) + diagCount(two), 0, "both files parse")
  val a = one.file.items[0].span
  val b = two.file.items[0].span
  assertEqualInt(a.startPos.fileId, 0, "file 0's item names file 0")
  assertEqualInt(b.startPos.fileId, 1, "file 1's item names file 1")
  assertEqualInt(a.startPos.line, 2, "file 0's item is on its line 2")
  assertEqualInt(b.startPos.line, 3, "file 1's item is on its own line 3")
  assertTrue(b.startPos.offset >= first.length, "file 1's offsets follow file 0's")
  assertTrue(not sameSpan(a, b), "spans of two files are distinct")
  assertTrue(spanWithin(b, two.file.items[0].span), "a span lies within itself")
  assertTrue(not spanWithin(a, two.file.items[0].span), "a span of another file is not within")
  assertTrue(spanKey(a) != spanKey(b), "span keys of two files differ")
  val single = parse(second)
  assertEqualInt(single.file.items[0].span.startPos.fileId, 0, "parse is file 0")
  assertEqualInt(single.file.items[0].span.startPos.offset, b.startPos.offset - first.length, "parse is base 0")
}

test "defPathParamCount counts the top-level parameters of a rendered DefPath" {
  assertEqualInt(defPathParamCount("P::f()"), 0, "no parameters")
  assertEqualInt(defPathParamCount("P::f(Int)"), 1, "one")
  assertEqualInt(defPathParamCount("P::Seed.base(String,Int)"), 2, "two")
  assertEqualInt(defPathParamCount("Seed.base(Int,Int,Int)"), 3, "a tail with no package")
  assertEqualInt(defPathParamCount("P::g(Map[String,Int],Int)"), 2, "a generic argument's comma is nested")
  assertEqualInt(defPathParamCount("P::h((A,B),C)"), 2, "a tuple's comma is nested")
  assertEqualInt(defPathParamCount("P::k((Int)->Int,Int)"), 2, "the > of a function type closes nothing")
  assertEqualInt(defPathParamCount("P::k(Int,(Int,Int)->Int,Int)"), 3, "a function type with two parameters")
  assertEqualInt(defPathParamCount("P::name"), -1, "no parameter list")
}

// #9390: an assignment is a statement, so a match arm whose body is one parses
// as a one-statement block.
test "a match arm whose body is a bare assignment parses" {
  val pr = parse(
    "package P\nfunc f(o: Option[Int]): Int {\n  var x = 0\n  match o { case Some(v) -> x = v; case None -> () }\n  x\n}\n"
  )
  assertEqualInt(diagCount(pr), 0, "the assignment arm parses")
  val compound = parse(
    "package P\nfunc g(o: Option[Int]): Int {\n  var x = 0\n  match o {\n    case Some(v) -> x += v\n    case None -> x = 1\n  }\n  x\n}\n"
  )
  assertEqualInt(diagCount(compound), 0, "compound and plain assignment arms on their own lines parse")
}

// docs/01 1.6, docs/grammar.ebnf 1.7, D1501: a newline ends a statement; only a line that
// begins with `.` continues the previous expression.
func bodyStmtCount(body: in String): Int {
  firstFuncBodyStmtCount(parse("package P\nfunc f(): Int {\n" + body + "}\n"))
}

func hasCode(pr: in ParseResult, code: in String): Bool {
  for d in pr.diagnostics {
    if d.code == code {
      return true
    }
  }
  false
}

test "a line that starts with minus is a new statement" {
  assertEqualInt(bodyStmtCount("  println(\"x\")\n  -1\n"), 2, "after a call")
  assertEqualInt(bodyStmtCount("  val a = 3\n  -1\n"), 2, "after a binding")
  assertEqualInt(bodyStmtCount("  val a = 3 - 1\n  a\n"), 2, "same-line subtraction is unchanged")
  assertEqualInt(bodyStmtCount("  val a = 3 -\n    1\n  a\n"), 2, "a trailing minus continues")
  assertEqualInt(diagCount(parse("package P\nfunc f(): Int {\n  println(\"x\")\n  -1\n}\n")), 0, "no diagnostic")
}

test "a multi-line member chain in a function body is one statement" {
  val pr = parse("package P\nfunc f(): Int {\n  val x = make()\n    .a(1)\n    .b(2)\n  x\n}\n")
  assertEqualInt(diagCount(pr), 0, "no diagnostic")
  assertEqualInt(firstFuncBodyStmtCount(pr), 2, "the chain is one binding, then x")
}

test "a line that starts with a binary-only operator is P0350" {
  assertTrue(
    hasCode(parse("package P\nfunc f(a: Int, b: Int): Int {\n  val s = a\n    + b\n  s\n}\n"), "P0350"),
    "plus"
  )
  assertTrue(
    hasCode(parse("package P\nfunc f(a: Bool, b: Bool): Bool {\n  val s = a\n    and b\n  s\n}\n"), "P0350"),
    "and"
  )
  assertTrue(
    hasCode(parse("package P\nfunc f(a: Int, b: Int): Bool {\n  val s = a\n    == b\n  s\n}\n"), "P0350"),
    "equals"
  )
}

test "a line start inside parentheses or after an operator continues" {
  assertEqualInt(
    diagCount(parse("package P\nfunc f(a: Int, b: Int): Int {\n  g(a\n    + b)\n}\n")),
    0,
    "inside parentheses"
  )
  assertEqualInt(
    diagCount(parse("package P\nfunc f(a: Int, b: Int): Int {\n  val s = a +\n    b\n  s\n}\n")),
    0,
    "a trailing operator"
  )
}

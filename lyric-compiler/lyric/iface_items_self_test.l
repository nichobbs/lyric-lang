//! iface_items_self_test.l - Lyric.IfaceItems (docs/70 phase 5b): the items built from a package
//! interface have the shapes of the declarations the package was built from.
@test_module
package Lyric.IfaceItemsSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.IfaceItems
import Lyric.TypeChecker

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

func joinLines(xs: in List[String]): String {
  var s = ""
  for x in xs {
    s = s + x + "\n"
  }
  s
}

/// The shapes of the source's own items and of the items built from its interface.
func shapesOf(src: in String): List[List[String]] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  var errs = ""
  for d in res.diagnostics {
    errs = errs + d.code + " " + d.message + "; "
  }
  assertEqual(errs, "", "the source checks")
  val fromSource = itemShapes(pr.file.items)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      val built = itemsOfIface(iface, res.symbols.interner, newMap())
      assertEqual(joinLines(built.notes), "", "nothing was inexpressible")
      val both: List[List[String]] = newList()
      both.add(fromSource)
      both.add(itemShapes(built.items))
      both
    }
    case Err(errs2) -> {
      assertTrue(false, "the interface builds: " + joinLines(errs2))
      newList()
    }
  }
}

func same(src: in String, label: in String) {
  val both = shapesOf(src)
  assertEqual(joinLines(both[1]), joinLines(both[0]), label)
}

test "functions: modes, defaults, async, purity and generics" {
  same(
    "package P\n\n@pure\npub func add(a: Int, b: Int): Int {\n  a + b\n}\n\npub func fill(buf: inout String, n: Int = 3) {\n}\n\npub async func later(x: Int): Int {\n  x\n}\n\npub func pick[T](a: in T, b: in T): T {\n  a\n}\n",
    "functions"
  )
}

test "records, unions, enums and constants" {
  same(
    "package P\n\npub record Point {\n  x: Int\n  y: Int = 0\n}\n\npub union Shape {\n  case Circle(radius: Int)\n  case Empty\n}\n\npub enum Color {\n  case Red\n  case Green\n}\n\npub const Max: Int = 100\n",
    "types"
  )
}

/// The initialiser of the `pub val` named `name` among the items built from the interface of `src`.
func builtValInit(src: in String, name: in String): ExprKind {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      for it in itemsOfIface(iface, res.symbols.interner, newMap()).items {
        match it.kind {
          case IVal(d) -> match d.pattern.kind { case PBinding(n, _) -> if n == name { return d.init.kind }; case _ -> () }
          case _ -> ()
        }
      }
    }
    case Err(errs) -> assertTrue(false, "the interface builds: " + joinLines(errs))
  }
  assertTrue(false, "no val named " + name)
  ELiteral(lit = LBool(value = false))
}

// A consumer inlines the values the producer inlines (and keeps in no field) and reads every other `pub val` from the
// producer's host class, which the item marks with a call of `panic` (D1534, D1565, #10335).
test "a pub val the producer inlines carries its value" {
  val src = "package P\n\npub val SMALL: Int = 7\npub val NEG: Int = -3\npub val BIG: Long = 4294967296i64\npub val WIDE: ULong = 18446744073709551615u64\npub val NAME: String = \"n\"\npub val ON: Bool = true\npub val C: Char = 'q'\npub val U: UInt = 4000000000u32\npub val B: Byte = 200u8\n"
  for name in ["SMALL", "NEG", "ON", "C", "U", "B"] {
    match builtValInit(src, name) {
      case ELiteral(_) -> ()
      case _ -> assertTrue(false, name + " keeps its value")
    }
  }
  for name in ["BIG", "WIDE", "NAME"] {
    match builtValInit(src, name) {
      case ECall(_, _) -> ()
      case _ -> assertTrue(false, name + " is marked as computed by the producer")
    }
  }
}

test "aliases, distinct types and ranges" {
  same("package P\n\npub type Age = Int range 0 ..= 150\npub alias Name = String\n", "aliases")
}

// `Plain` and `Send` are not derive markers (`markerNames`): the interface names the bound by the reserved path
// `marker::<name>`, which the items spell as the bare name the checker accepts (docs/70 phase 5c, D1551).
test "a Plain bound is written as its bare name" {
  same("package P\n\npub func keep[T](x: in T): T\n  where T: Plain\n{\n  x\n}\n", "plain bound")
}

test "interfaces and bounds" {
  same(
    "package P\n\npub interface Show {\n  func show(self: in Self): String\n}\n\npub func render[T](x: in T): String\n  where T: Show\n{\n  \"\"\n}\n",
    "interfaces"
  )
}

test "impls of public types are items of the interface" {
  same(
    "package P\n\npub interface Show {\n  func show(self: in Self): String\n}\n\npub record Point {\n  x: Int\n}\n\nimpl Show for Point {\n  func show(self: in Point): String {\n    \"p\"\n  }\n}\n",
    "impls"
  )
}

test "private declarations are not items of the interface" {
  val both = shapesOf("package P\n\nfunc hidden(): Int {\n  1\n}\n\npub func shown(): Int {\n  1\n}\n")
  assertEqual(joinLines(both[1]), joinLines(both[0]), "private")
}

test "a reader that does not use bodies ignores the method declarations under a generic impl (D1227)" {
  same(
    "package P\n\npub interface Sized {\n  func size(self: in Self): Int\n}\n\npub record Box[T] {\n  value: T\n}\n\nimpl[T] Sized for Box[T] {\n  func size(self: in Box[T]): Int {\n    1\n  }\n}\n",
    "generic impls"
  )
}

test "a marker bound is rebuilt as the marker, not as its reserved key (D1310)" {
  same("package P\n\npub func sub2[T](a: in T, b: in T): T where T: Sub {\n  a - b\n}\n", "marker bound")
}

/// The encoded interface of `src`, as a dependency's bytes.
func bytesOf(src: in String): slice[Byte] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> b.bytes
    case IOUnrecordable(rs) -> {
      assertTrue(false, "the interface records: " + joinLines(rs));
      [1u8]
    }
    case IORoundTrip(msg) -> {
      assertTrue(false, "the interface round-trips: " + msg);
      [1u8]
    }
  }
}

test "a consumer's checker reads a package whose defaults are carried from its interface (D1541)" {
  val bytes = bytesOf(
    "package P\n\npub func fill(buf: inout String, n: Int = 3) {\n}\n\npub record Point {\n  x: Int\n  y: Int = 0\n}\n"
  )
  match checkerItemsOfBytes(bytes, newMap()) {
    case Some(built) -> {
      assertEqual(toString(built.notes.count), "0", "nothing inexpressible")
      assertEqual(toString(built.items.count), "2", "the function and the record")
    }
    case None -> assertTrue(false, "the interface is readable by a checker")
  }
}

test "a generic protected type with a field default is read from the interface (D1561)" {
  val bytes = bytesOf(
    "package P\n\npub protected type Cell[T] {\n  var n: Int = 1\n\n  func get(): Int {\n    n\n  }\n}\n"
  )
  assertTrue(isSome(checkerItemsOfBytes(bytes, newMap())), "a consumer never places a protected field's default")
}

test "an interface that does not decode is not a checker's source (D1541)" {
  val junk: slice[Byte] = [1u8, 2u8, 3u8]
  assertTrue(not isSome(checkerItemsOfBytes(junk, newMap())), "junk bytes")
}

test "a default the interface does not carry keeps a package on its contract source (D1541)" {
  val pr = parse("package P\n\npub func fill(n: Int = 3): Int {\n  n\n}\n")
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      assertTrue(defaultsCarried(iface), "a literal default is carried")
      val stripped: List[IfDecl] = newList()
      for d in iface.decls {
        match d.detail {
          case IfDFunc(tps, params, ret, isAsync, isAxiom, isPure, isGenerator) -> {
            val ps: List[IfParam] = newList()
            for p in params {
              ps.add(p.copy(dflt = None))
            }
            stripped.add(d.copy(detail = IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator)))
          }
          case _ -> stripped.add(d)
        }
      }
      assertFalse(defaultsCarried(iface.copy(decls = stripped)), "a default with no carried form is not")
    }
    case Err(errs) -> assertTrue(false, "the interface builds: " + joinLines(errs))
  }
}

/// The items of the interface `src` builds.
func itemsOf(src: in String): List[Item] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> itemsOfIface(iface, res.symbols.interner, newMap()).items
    case Err(errs) -> {
      assertTrue(false, "the interface builds: " + joinLines(errs))
      newList()
    }
  }
}

test "an interface member declared with a body is a default method, and Self is the receiver's own type (D1541)" {
  val items = itemsOf(
    "package P\n\npub interface Holder[T] {\n  func get(self: in Self): T\n  func twice(self: in Self, x: in T): T = x\n}\n"
  )
  var required = 0
  var provided = 0
  var selfKinds = 0
  for it in items {
    match it.kind {
      case IInterface(decl) -> {
        for m in decl.members {
          match m {
            case IMSig(sig) -> {
              required = required + 1
              match sig.params[0].ty.kind {
                case TSelf -> {
                  selfKinds = selfKinds + 1
                }
                case _ -> ()
              }
            }
            case IMFunc(fn) -> {
              provided = provided + 1
              match fn.params[0].ty.kind {
                case TSelf -> {
                  selfKinds = selfKinds + 1
                }
                case _ -> ()
              }
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertEqual(toString(required), "1", "one required member")
  assertEqual(toString(provided), "1", "one default member")
  assertEqual(toString(selfKinds), "2", "both receivers are Self")
}

test "overloads of a record's method have spans that tell them apart (D1541)" {
  val items = itemsOf(
    "package P\n\npub record Pack {\n  value: Int\n\n  func combine(self: in Pack): Int {\n    self.value\n  }\n\n  func combine(self: in Pack, v: Int): Int {\n    v\n  }\n}\n"
  )
  val starts: List[Int] = newList()
  for it in items {
    match it.kind {
      case IRecord(decl) -> {
        for m in decl.members {
          match m {
            case RMFunc(fn) -> starts.add(fn.span.startPos.offset)
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertEqual(toString(starts.count), "2", "both overloads")
  assertTrue(starts[0] != starts[1], "distinct spans")
}

test "two declarations of one key keep a package on its contract source (D1541)" {
  val pr = parse("package P\n\npub func f(n: Int): Int {\n  n\n}\n")
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      assertTrue(keysUnique(iface), "one declaration")
      val twice: List[IfDecl] = newList()
      for d in iface.decls {
        twice.add(d)
        twice.add(d)
      }
      assertFalse(keysUnique(iface.copy(decls = twice)), "a key twice")
    }
    case Err(errs) -> assertTrue(false, "the interface builds: " + joinLines(errs))
  }
}

//! callsite_self_test.l - Lyric.CallsiteExpand: the entry points of public functions with preconditions (docs/70 §10.2).
@test_module
package Lyric.CallsiteSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.CallsiteExpand

func expandOf(src: in String): SourceFile {
  val origins: Map[String, Span] = newMap()
  expandEntries(parse(src).file, origins)
}

func names(file: in SourceFile): List[String] {
  val res: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IFunc(d) -> res.add(d.name)
      case _ -> ()
    }
  }
  res
}

func funcNamed(file: in SourceFile, name: in String): FunctionDecl {
  for it in file.items {
    match it.kind {
      case IFunc(d) -> if d.name == name { return d }
      case _ -> ()
    }
  }
  panic("no function " + name)
}

func requiresCount(d: in FunctionDecl): Int {
  var n = 0
  for c in d.contracts {
    match c {
      case CCRequires(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  n
}

test "a public function with requires: gets a precondition and a body entry" {
  val f = expandOf(
    "package P\n\npub func sub(a: Int, b: Int = 1): Int\n  requires: a >= b\n  ensures: result >= 0\n{\n  a - b\n}\n"
  )
  val ns = names(f)
  assertEqualInt(ns.count, 3, "the original and two helpers")
  val pre = funcNamed(f, preName("sub"))
  assertEqualInt(pre.params.count, 3, "the parameters and the call site")
  assertEqual(pre.params[2].name, siteParam, "the site is last")
  assertEqualInt(requiresCount(pre), 1, "the precondition moved to the entry")
  assertEqualInt(pre.contracts.count, 1, "no postcondition on the check")
  assertFalse(isSome(pre.params[1].dflt), "a helper takes every argument")
  val body = funcNamed(f, bodyName("sub"))
  assertEqualInt(requiresCount(body), 0, "the body never re-checks")
  assertEqualInt(body.contracts.count, 1, "the body keeps its postcondition")
  assertEqualInt(requiresCount(funcNamed(f, "sub")), 1, "the function itself is untouched")
}

test "generated items are private and the file still type-checks" {
  val f = expandOf("package P\n\npub func half(a: Int): Int\n  requires: a >= 0\n{\n  a / 2\n}\n")
  for it in f.items {
    match it.kind {
      case IFunc(d) -> if d.name.startsWith("__lyric_") {
        assertFalse(isSome(it.visibility), d.name + " is private")
      }
      case _ -> ()
    }
  }
  val res = check(f)
  for d in res.diagnostics {
    assertTrue(false, "unexpected: " + d.code + " " + d.message)
  }
}

test "an inout parameter is checked by value and passed by reference to the body" {
  val f = expandOf("package P\n\npub func byRef(a: inout Int): Int\n  requires: a > 0\n{\n  a\n}\n")
  assertTrue(isInMode(funcNamed(f, "__lyric_pre_byRef").params[0].mode), "the check takes the value")
  assertFalse(isInMode(funcNamed(f, "__lyric_body_byRef").params[0].mode), "the body takes the reference")
}

func isInMode(m: in ParamMode): Bool {
  match m {
    case PMIn -> true
    case _ -> false
  }
}

test "functions that cannot split keep only the in-callee check" {
  val f = expandOf(
    "package P\n\nfunc priv(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\npub func noPre(a: Int): Int {\n  a\n}\n\n" +
      "pub func byOut(a: out Int): Int\n  requires: true\n{\n  a = 1\n  a\n}\n\npub async func later(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\n" +
      "@axiom\npub func ax(a: Int): Int\n  requires: a > 0\n"
  )
  for n in names(f) {
    assertFalse(n.startsWith("__lyric_"), "no helper: " + n)
  }
}

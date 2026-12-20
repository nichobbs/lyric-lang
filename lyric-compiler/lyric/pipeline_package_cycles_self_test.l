//! pipeline_package_cycles_self_test.l — the project front ends' package ordering and cycle gate
//! (`Lyric.Pipeline.pipeProjectPackageCycles`, `pipeCheckPackageCycles`, `pipeDependencyOrder`, B0020, D1460, D1479): a ring,
//! a package that imports itself (a merged `@test_module`, not a cycle), a diamond, disjoint groups, a package of several
//! files named once, the diagnostic into a collecting and a printing sink, and the internal error a package that cannot be
//! ordered is.  The end-to-end half is `scripts/ci/package-cycle-e2e.sh`.
@test_module
package Lyric.PipelinePackageCyclesSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Parser
import Lyric.Pipeline
import Lyric.DiagnosticUtil as DiagUtil

func pkg(name: in String, imports: in List[String]): SourceFile {
  var src = "package " + name + "\n"
  for i in imports {
    src = src + "import " + i + "\n"
  }
  src = src + "pub func f(): Int { 1 }\n"
  val pr = parse(src)
  if pr.diagnostics.count > 0 {
    panic("pkg: " + pr.diagnostics[0].code + ": " + pr.diagnostics[0].message)
  }
  pr.file
}

func one(a: in String): List[String] {
  val l: List[String] = newList()
  l.add(a)
  l
}

func two(a: in String, b: in String): List[String] {
  val l: List[String] = newList()
  l.add(a)
  l.add(b)
  l
}

func none(): List[String] {
  newList()
}

func joinGroup(g: in List[String]): String {
  var s = ""
  for n in g {
    s = s + n + ";"
  }
  s
}

func joinGroups(gs: in List[List[String]]): String {
  var s = ""
  for g in gs {
    s = s + "[" + joinGroup(g) + "]"
  }
  s
}

func joinOrder(o: in List[Int]): String {
  var s = ""
  for i in o {
    s = s + toString(i) + ","
  }
  s
}

func orderOf(files: in List[SourceFile]): String {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  match pipeDependencyOrder(collectDiagnostics(located), files) {
    case Some(o) -> joinOrder(o)
    case None -> "none"
  }
}

func files3(a: in SourceFile, b: in SourceFile, c: in SourceFile): List[SourceFile] {
  val l: List[SourceFile] = newList()
  l.add(a)
  l.add(b)
  l.add(c)
  l
}

test "a ring of three packages is one group in the manifest's order" {
  val fs = files3(pkg("A", one("B")), pkg("B", one("C")), pkg("C", one("A")))
  assertEqual(joinGroups(pipeProjectPackageCycles(fs)), "[A;B;C;]", "ring")
}

test "a ring listed in another order names its packages in the manifest's order" {
  val fs = files3(pkg("C", one("A")), pkg("A", one("B")), pkg("B", one("C")))
  assertEqual(joinGroups(pipeProjectPackageCycles(fs)), "[C;A;B;]", "ring, other order")
}

test "a package that imports its own package is not a cycle" {
  val fs = files3(pkg("A", one("A")), pkg("B", one("A")), pkg("C", none()))
  assertEqual(joinGroups(pipeProjectPackageCycles(fs)), "", "self import")
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  assertTrue(pipeCheckPackageCycles(collectDiagnostics(located), fs), "a merged test module passes the gate")
  assertEqualInt(located.count, 0, "and reports nothing")
}

test "a diamond is not a cycle and is ordered dependencies first" {
  val l: List[SourceFile] = newList()
  l.add(pkg("Top", two("Left", "Right")))
  l.add(pkg("Left", one("Base")))
  l.add(pkg("Right", one("Base")))
  l.add(pkg("Base", none()))
  assertEqual(joinGroups(pipeProjectPackageCycles(l)), "", "diamond")
  assertEqual(orderOf(l), "3,1,2,0,", "Base, Left, Right, Top")
}

test "two disjoint rings are two groups, and a package outside both is in neither" {
  val l: List[SourceFile] = newList()
  l.add(pkg("A", one("B")))
  l.add(pkg("X", one("Y")))
  l.add(pkg("B", one("A")))
  l.add(pkg("Lone", one("A")))
  l.add(pkg("Y", one("X")))
  assertEqual(joinGroups(pipeProjectPackageCycles(l)), "[A;B;][X;Y;]", "two groups")
}

test "a package that reaches a ring without being in it is not named" {
  val l: List[SourceFile] = newList()
  l.add(pkg("Consumer", one("A")))
  l.add(pkg("A", one("B")))
  l.add(pkg("B", one("A")))
  assertEqual(joinGroups(pipeProjectPackageCycles(l)), "[A;B;]", "only the ring")
}

test "a package of several files is named once in its group" {
  val l: List[SourceFile] = newList()
  l.add(pkg("A", one("B")))
  l.add(pkg("A", none()))
  l.add(pkg("B", one("C")))
  l.add(pkg("B", one("C")))
  l.add(pkg("C", one("A")))
  assertEqual(joinGroups(pipeProjectPackageCycles(l)), "[A;B;C;]", "A, B and C once each")
}

test "the imports of every file of a package count, not only the first file's" {
  val l: List[SourceFile] = newList()
  l.add(pkg("A", none()))
  l.add(pkg("B", one("A")))
  l.add(pkg("A", one("B")))
  assertEqual(joinGroups(pipeProjectPackageCycles(l)), "[A;B;]", "a ring closed by A's second file")
}

test "the check collects one B0020 per group naming every package, and prints nothing" {
  val l: List[SourceFile] = newList()
  l.add(pkg("A", one("B")))
  l.add(pkg("B", one("A")))
  l.add(pkg("X", one("Y")))
  l.add(pkg("Y", one("X")))
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  assertFalse(pipeCheckPackageCycles(collectDiagnostics(located), l), "a cycle fails the gate")
  assertEqualInt(located.count, 2, "one diagnostic per group")
  assertEqual(located[0].diagnostic.code, "B0020", "the code")
  assertTrue(
    located[0].diagnostic.message.contains("A, B import each other"),
    "the first group's message: " + located[0].diagnostic.message
  )
  assertTrue(located[1].diagnostic.message.contains("X, Y import each other"), "the second group's message")
}

test "a project with no cycle passes the check" {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val fs = files3(pkg("A", one("B")), pkg("B", one("C")), pkg("C", none()))
  assertTrue(pipeCheckPackageCycles(collectDiagnostics(located), fs), "a chain passes")
  assertEqualInt(located.count, 0, "and reports nothing")
}

test "packages are ordered after the packages they import, ties in input order" {
  assertEqual(
    orderOf(files3(pkg("A", one("B")), pkg("B", one("C")), pkg("C", none()))),
    "2,1,0,",
    "a chain, listed top first"
  )
  assertEqual(
    orderOf(files3(pkg("A", none()), pkg("B", none()), pkg("C", none()))),
    "0,1,2,",
    "independent packages keep their order"
  )
  assertEqual(
    orderOf(files3(pkg("A", one("A")), pkg("B", one("A")), pkg("C", none()))),
    "0,1,2,",
    "a self import orders nothing"
  )
}

test "packages that cannot be ordered are the internal error I0001, never an order" {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val ring = files3(pkg("A", one("B")), pkg("B", one("C")), pkg("C", one("A")))
  match pipeDependencyOrder(collectDiagnostics(located), ring) {
    case Some(o) -> panic("a ring was given the order " + joinOrder(o))
    case None -> ()
  }
  assertEqualInt(located.count, 1, "one diagnostic")
  assertEqual(located[0].diagnostic.code, "I0001", "the internal error")
  assertTrue(
    located[0].diagnostic.message.contains("A, B, C"),
    "it names the packages: " + located[0].diagnostic.message
  )
  assertTrue(located[0].diagnostic.message.contains("B0020"), "it says the cycle gate did not report")
}

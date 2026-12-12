//! mono_result_audit_self_test.l - the consumers of `Lyric.Mono.MonoResult`
//! (docs/70 phase 4c part 19, #8613).
//!
//! The AST monomorphiser's result is read by `Lyric.Pipeline.pipeCheckAndMono`
//! and nowhere else.  Retiring the AST specialisation copies (the bridge
//! allocating method rows from `pipeFunctionList` instead of from the AST
//! mono output) must not lose any of what each field carries, so this test
//! pins which field has which consumer, as counts over the compiler sources:
//! a field that gains a consumer, a second caller of an AST mono entry point,
//! or a new field makes it fail, and the author accounts for it (a diagnostic
//! ported to `Lyric.Tir.Mono`, or a rewrite output moved into the typed IR)
//! before the table below is updated.
//!
//!   lyric test lyric-compiler/lyric/mono_result_audit_self_test.l
//!
//! Run from the repository root, or from a directory below it.
@test_module
package Lyric.MonoResultAuditSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Std.File as File
import Std.Environment as Environment

// The fields of `MonoResult` and the consumers each has today:
//   file         the specialised items (generics removed, copies appended)
//   rewrites     none: its own comment says it is not needed for correctness
//   diagnostics  the M0001 to M0006 gate
//   unsignedSpecs, structSpecs, charSpecs  the re-check list (M0007, M0009)
//   foreignSpecs the foreign dot-call, propagate, function-value and
//                unit-lambda rewrites, call arities, callee sites
val expectedFields: String = "file,rewrites,diagnostics,unsignedSpecs,structSpecs,charSpecs,foreignSpecs"

func rootPrefix(): String {
  val fromEnv = Environment.getVarOrDefault("LYRIC_REPO_ROOT", "")
  val cands: List[String] = newList()
  if Str.length(fromEnv) > 0 {
    cands.add(fromEnv + "/")
  }
  cands.add("")
  cands.add("../")
  cands.add("../../")
  cands.add("../../../")
  var found = ""
  var hit = false
  for c in cands {
    if not hit and File.fileExists(c + "lyric-compiler/lyric/mono.l") {
      found = c
      hit = true
    }
  }
  found
}

func isCommentLine(line: in String): Bool {
  Str.startsWith(Str.trim(line), "//")
}

// The source text with its comment lines blanked, so a mention in prose does
// not count as a consumer.
func codeOf(text: in String): String {
  val parts: List[String] = newList()
  for line in Str.split(text, "\n") {
    if not isCommentLine(line) {
      parts.add(line)
    }
  }
  Str.joinList("\n", parts)
}

func countOf(hay: in String, needle: in String): Int {
  var n = 0
  var from = 0
  var go = true
  while go {
    match Str.indexOfFrom(hay, needle, from) {
      case Some(i) -> {
        n = n + 1
        from = i + Str.length(needle)
      }
      case None -> {
        go = false
      }
    }
  }
  n
}

func isScanned(path: in String): Bool {
  Str.endsWith(path, ".l") and not Str.endsWith(path, "_self_test.l") and not Str.contains(path, "/testdata/") and
    not Str.contains(path, "/lyric/tir/") and
    not Str.endsWith(path, "/lyric/mono.l")
}

// The code of every compiler source that can consume an AST mono result.
func scannedCode(): String {
  val root = rootPrefix()
  val files = match File.listFilesRecursive(root + "lyric-compiler") { case Ok(fs) -> fs; case Err(_) -> newList() }
  val parts: List[String] = newList()
  for f in files {
    if isScanned(f) {
      parts.add(codeOf(File.readTextOrPanic(f)))
    }
  }
  Str.joinList("\n", parts)
}

func recordFieldNames(): String {
  val text = File.readTextOrPanic(rootPrefix() + "lyric-compiler/lyric/mono.l")
  val names: List[String] = newList()
  var inside = false
  var done = false
  for line in Str.split(text, "\n") {
    if not done {
      if inside {
        if Str.startsWith(line, "}") {
          done = true
        } else if not isCommentLine(line) {
          match Str.indexOf(line, ":") {
            case Some(i) -> {
              if Str.startsWith(line, "  ") and not Str.startsWith(line, "   ") {
                names.add(Str.trim(Str.substring(line, 0, i)))
              }
            }
            case None -> {
            }
          }
        }
      } else if Str.startsWith(line, "pub record MonoResult {") {
        inside = true
      }
    }
  }
  Str.joinList(",", names)
}

func useCount(code: in String, field: in String): Int {
  countOf(code, "monoRes0." + field) + countOf(code, "monoRes." + field)
}

func fieldUses(code: in String): String {
  val parts: List[String] = newList()
  for f in Str.split(expectedFields, ",") {
    var n = useCount(code, f)
    // A field with a name of its own is counted under any variable.
    if f != "file" and f != "diagnostics" {
      n = countOf(code, "." + f)
    }
    parts.add(f + "=" + toString(n))
  }
  Str.joinList(",", parts)
}

test "MonoResult has exactly the fields this audit accounts for" {
  assertEqual(
    recordFieldNames(),
    expectedFields,
    "a new MonoResult field needs a consumer audit: port what it carries to Tir.Mono or the typed IR, then extend this test"
  )
}

test "each MonoResult field has exactly the consumers this audit accounts for" {
  assertEqual(
    fieldUses(scannedCode()),
    "file=2,rewrites=0,diagnostics=2,unsignedSpecs=1,structSpecs=1,charSpecs=1,foreignSpecs=7",
    "a MonoResult field gained or lost a consumer: show where its information now comes from, then update this test"
  )
}

test "the AST mono entry points have the callers this audit accounts for" {
  val code = scannedCode()
  val calls = "monoFile=" + toString(countOf(code, "monoFile(")) + ",monoFileWithImports=" +
    toString(countOf(code, "monoFileWithImports(")) +
    ",monoFileWithLambdaTypes=" +
    toString(countOf(code, "monoFileWithLambdaTypes(")) +
    ",desugarRecordCopiesFile=" +
    toString(countOf(code, "desugarRecordCopiesFile("))
  assertEqual(
    calls,
    "monoFile=0,monoFileWithImports=0,monoFileWithLambdaTypes=2,desugarRecordCopiesFile=0",
    "a new caller of an AST mono entry point reads MonoResult outside pipeCheckAndMono: audit it"
  )
}

//! verifier/proven.l - which functions of a package a proof run discharged (docs/70 §10.3, D1187).
//!
//! `lyric build --prove` proves each file of a library package as `lyric prove` does, then reads the
//! summaries here: a function is discharged when every goal and every vacuity check labelled with its name
//! discharged and no error is reported inside its span.  The hash of its goals goes into the package
//! interface (`Lyric.VerifierIface.resolveProven` adds the callee rule).
package Lyric.Verifier

import Std.Core
import Std.Collections
import Std.Hash as Hash
import Std.Encoding as Enc
import Std.Sort as Sort
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.VerifierIface.{DischargedFn, callerKeyOf, verifierVersion}

/// A file of the package with the summary of proving it.
pub record ProvedFile {
  file: SourceFile
  summary: ProofSummary
}

// The function a goal label names: the label without its `$pre`, `$post` or `$side` suffix.
func labelFunction(label: in String): String {
  var cut = -1
  var i = 0
  while i < label.length {
    if label.substring(i, 1) == "$" {
      cut = i
    }
    i = i + 1
  }
  if cut < 0 {
    label
  } else {
    label.substring(0, cut)
  }
}

func within(inner: in Span, outer: in Span): Bool {
  inner.startPos.fileId == outer.startPos.fileId and inner.startPos.offset >= outer.startPos.offset and
    inner.endPos.offset <= outer.endPos.offset
}

func sortedLines(xs: in List[String]): List[String] {
  val sorted = Sort.sort(xs.toArray(), { a, b -> Str.compare(a, b) })
  val res: List[String] = newList()
  var i = 0
  while i < sorted.length {
    res.add(sorted[i])
    i = i + 1
  }
  res
}

/// A function whose proof has no goals or vacuity checks (a body-less or `@axiom` function, or one the verifier does not
/// model) is never discharged: nothing was proved of it.  A callee that assumes a postcondition and is such a function
/// leaves its callers unproven too (`Lyric.VerifierIface.resolveProven`); an `@axiom` callee is trusted by its level.
/// The label of a goal is `<function>$pre`, `$post` or `$side` (`vcgen_goals.l`): the function is the part before the
/// last `$`, so a new goal kind must keep that shape.
/// The functions of package `pkg` whose proof discharged, with the hash of their goals.  A name two
/// functions of the package share (overloads, also across files) is never discharged: the goals of both carry
/// the one label.  A function inside a file that reports an error no function span contains is not
/// discharged either, since the error cannot be said to be elsewhere.
pub func dischargedFunctions(pkg: in String, files: in List[ProvedFile]): List[DischargedFn] {
  val counts: Map[String, Int] = newMap()
  for pf in files {
    for it in pf.file.items {
      match it.kind {
        case IFunc(fn) -> counts.add(fn.name, (match mapGet(counts, fn.name) { case Some(c) -> c; case None -> 0 }) + 1)
        case _ -> ()
      }
    }
  }
  val res: List[DischargedFn] = newList()
  for pf in files {
    var unattributed = false
    for d in pf.summary.diagnostics {
      match d.severity {
        case DiagError -> {
          var inside = false
          for it in pf.file.items {
            match it.kind {
              case IFunc(fn) -> if within(d.span, fn.span) { inside = true }
              case _ -> ()
            }
          }
          if not inside {
            unattributed = true
          }
        }
        case DiagWarning -> ()
      }
    }
    if unattributed {
      continue
    }
    for it in pf.file.items {
      match it.kind {
        case IFunc(fn) -> {
          if (match mapGet(counts, fn.name) { case Some(c) -> c == 1; case None -> false }) and isSome(fn.body) {
            var broken = false
            for d in pf.summary.diagnostics {
              match d.severity {
                case DiagError -> if within(d.span, fn.span) { broken = true }
                case DiagWarning -> ()
              }
            }
            val lines: List[String] = newList()
            for r in pf.summary.results {
              if labelFunction(r.goal.label) == fn.name {
                match r.outcome {
                  case Discharged -> if r.translated {
                    lines.add(r.goal.label + "\n" + prettyTerm(goalAsImplication(r.goal)))
                  } else {
                    broken = true
                  }
                  case _ -> {
                    broken = true
                  }
                }
              }
            }
            for r in pf.summary.vacuityChecks {
              if labelFunction(r.goal.label) == fn.name {
                match r.outcome {
                  case Discharged -> lines.add(r.goal.label + "\n" + prettyTerm(goalAsImplication(r.goal)))
                  case _ -> {
                    broken = true
                  }
                }
              }
            }
            if not broken and lines.count > 0 {
              var text = verifierVersion()
              for ln in sortedLines(lines) {
                text = text + "\n" + ln
              }
              res.add(DischargedFn(key = callerKeyOf(pkg, fn), goalHash = Str.toLower(Hash.sha256OfBytes(Enc.encodeUtf8(text)))))
            }
          }
        }
        case _ -> ()
      }
    }
  }
  res
}

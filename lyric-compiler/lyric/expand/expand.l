//! expand.l - Lyric.Expand
//!
//! Support shared by the declaration-expansion passes (derives, the weaver;
//! docs/70 section 7.1, D370): they run before the checker, so what they
//! generate is checked like user code, and the checker's span-keyed side
//! tables (`spanKey`) need every generated node to carry a span of its own.
//!
//! A generated node takes the positions of the declaration that caused it and a
//! `gen` number of its own (D1707), which `spanKey` includes, so it reads as that
//! declaration to a diagnostic or a line table and as itself to the checker's
//! tables. `origins` maps each generated span key to the cause, and
//! `relocateDiagnostics` reports a diagnostic found in generated code at the
//! declaration.
package Lyric.Expand

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator

/// The highest offset any span of `file` ends at.
func maxOffset(file: in SourceFile): Int {
  var m = file.span.endPos.offset
  for it in file.items {
    if it.span.endPos.offset > m {
      m = it.span.endPos.offset
    }
  }
  for imp in file.imports {
    if imp.span.endPos.offset > m {
      m = imp.span.endPos.offset
    }
  }
  m
}

/// The first offset beyond every span of `file`, where `shiftGenerated` moves items parsed from generated text.
pub func generatedSpanBase(file: in SourceFile): Int {
  maxOffset(file) + 1
}

/// The key under which `origins` records a generated span.
pub func generatedSpanKey(sp: in Span): String {
  spanKey(sp)
}

/// The passes that generate with an `origins` map of their own take a number each, so their `gen` numbers never meet
/// those of the passes that share a build's map (derives, the weaver, entry points; `sharedPass`), or each other's
/// (D1707).
pub val sharedPass: Int = 0

pub val stubbablePass: Int = 1

pub val implDefaultsPass: Int = 2

pub val inheritedDefaultsPass: Int = 3

pub val implAdaptersPass: Int = 4

pub val projectablePass: Int = 5

/// The span `gen` of the next node pass `pass` records in `origins`.  It depends only on the build's input and the pass
/// order, never on what the process compiled before, so names made from it are the same from run to run.
func nextGen(pass: in Int, origins: in Map[String, Span]): Int {
  pass * 16777216 + origins.count + 1
}

/// A span for a node generated because of the declaration at `cause`; records `cause` as its origin.  The node has the
/// cause's positions and a `gen` number of its own (D1707).  With `keepSourceLines` a node that has a source position
/// of its own (advice copied from an aspect) keeps that position, and a node without one takes the cause's line with
/// column 0, which `isGeneratedSpan` reads as "no line-table row".  Without it every node takes the cause's position.
func freshSpan(
  pass: in Int, like: in Span, cause: in Span, origins: in Map[String, Span], keepSourceLines: in Bool
): Span {
  val own = keepSourceLines and like.startPos.line > 0
  val src = if own { like } else { cause }
  val col = if keepSourceLines and not own { 0 } else { src.startPos.column }
  val start = src.startPos.copy(column = col)
  val sp = Span(startPos = start, endPos = src.endPos, gen = nextGen(pass, origins))
  origins.add(spanKey(sp), cause)
  sp
}

func respanFunc(d: in FunctionDecl, sp: in Span): FunctionDecl {
  d.copy(span = sp)
}

/// `items`, generated because of the declaration at `cause`, with a fresh
/// span on every item, function and expression, statement and pattern in
/// them. `file` supplies the package context the traversal rebuilds
/// (only its items are replaced).
pub func respanGenerated(
  file: in SourceFile,
  items: in List[Item],
  cause: in Span,
  origins: in Map[String, Span],
  keepSourceLines: in Bool = false,
  pass: in Int = 0,
): List[Item] {
  val mapped = mapFileNodes(
    file.copy(items = items),
    { e: Expr ->
      val sp = freshSpan(pass, e.span, cause, origins, keepSourceLines)
      match e.kind {
        case EPath(p) -> {
          // The checker keys a call's resolved callee by the callee path's own
          // span, so a path takes a span of its own as well: the expression's
          // for a single segment (where the parser has them equal), another
          // fresh one for a qualified path.
          val ps = if p.segments.count == 1 { sp } else { freshSpan(pass, p.span, cause, origins, keepSourceLines) }
          e.copy(kind = EPath(path = p.copy(span = ps)), span = sp)
        }
        case _ -> e.copy(span = sp)
      }
    },
    { s: Statement -> s.copy(span = freshSpan(pass, s.span, cause, origins, keepSourceLines)) },
    { p: Pattern -> p.copy(span = freshSpan(pass, p.span, cause, origins, keepSourceLines)) }
  )
  val res: List[Item] = newList()
  for it in mapped.items {
    val sp = freshSpan(pass, it.span, cause, origins, keepSourceLines)
    match it.kind {
      case IFunc(d) -> res.add(it.copy(kind = IFunc(decl = respanFunc(d, sp)), span = sp))
      case _ -> res.add(it.copy(span = sp))
    }
  }
  res
}

/// `items` with a fresh declaration span on every method of an `impl`, for a generated `impl` whose methods stand
/// beside declarations they were copied from: the checker finds a dependency's method by package, name and span.
pub func respanImplMethods(
  items: in List[Item], cause: in Span, origins: in Map[String, Span], pass: in Int = 0
): List[Item] {
  val res: List[Item] = newList()
  for it in items {
    match it.kind {
      case IImpl(decl) -> {
        val members: List[ImplMember] = newList()
        for m in decl.members {
          match m {
            case IMplFunc(fn) -> members.add(IMplFunc(fn = respanFunc(fn, freshSpan(pass, fn.span, cause, origins, false))))
            case IMplAssoc(a) -> members.add(IMplAssoc(assoc = a))
          }
        }
        res.add(it.copy(kind = IImpl(decl = decl.copy(members = members))))
      }
      case _ -> res.add(it)
    }
  }
  res
}

/// `diags` with a diagnostic found in generated code (its span a key of
/// `origins` that package `pkg` generated, `originPkgs`) reported at the
/// declaration that caused the code, and a warning there dropped: the user
/// cannot fix generated code, so only an error surfaces.  `spanKey` carries no
/// file, so a real span of another package can equal a key one package
/// generated; only the keys of `pkg` itself relocate (#9271).
pub func relocateDiagnostics(
  pkg: in String,
  origins: in Map[String, Span],
  originPkgs: in Map[String, String],
  diags: in List[Diagnostic],
): List[Diagnostic] {
  if origins.count == 0 {
    return diags
  }
  val res: List[Diagnostic] = newList()
  for d in diags {
    val key = spanKey(d.span)
    val ownKey = match mapGet(originPkgs, key) { case Some(p) -> p == pkg; case None -> false }
    match mapGet(origins, key) {
      case Some(cause) -> {
        if not ownKey {
          res.add(d)
        } else if d.severity == DiagError {
          res.add(d.copy(span = cause, message = d.message + " (in code generated for this declaration)"))
        }
      }
      case None -> res.add(d)
    }
  }
  res
}

func shiftPos(p: in Position, delta: in Int): Position {
  p.copy(offset = p.offset + delta)
}

func shiftSpan(sp: in Span, delta: in Int): Span {
  Span(startPos = shiftPos(sp.startPos, delta), endPos = shiftPos(sp.endPos, delta))
}

/// `items`, parsed on their own from generated text, moved by `delta` offsets
/// so they sit beyond every span of the package they join: each node's offsets
/// move together, so spans still nest as they did in the parse, and a callee
/// path (which the checker keys a call's resolved callee by) is moved with its
/// expression.  `delta` must put the items beyond every offset of the file and
/// of the other items moved (docs/70 section 7.1).
pub func shiftGenerated(file: in SourceFile, items: in List[Item], delta: in Int): List[Item] {
  val mapped = mapFileNodes(
    file.copy(items = items),
    { e: Expr ->
      match e.kind {
        case EPath(p) -> e.copy(
          kind = EPath(path = p.copy(span = shiftSpan(p.span, delta))),
          span = shiftSpan(e.span, delta)
        )
        case _ -> e.copy(span = shiftSpan(e.span, delta))
      }
    },
    { s: Statement -> s.copy(span = shiftSpan(s.span, delta)) },
    { p: Pattern -> p.copy(span = shiftSpan(p.span, delta)) }
  )
  val res: List[Item] = newList()
  for it in mapped.items {
    val sp = shiftSpan(it.span, delta)
    match it.kind {
      case IFunc(d) -> res.add(it.copy(kind = IFunc(decl = d.copy(span = sp)), span = sp))
      case _ -> res.add(it.copy(span = sp))
    }
  }
  res
}

//! externtypes.l - parameters, results, locals and record fields of `extern type`s (a class and two structs) passed through
//! TIR-lowered functions on dotnet (docs/70 phase 4c, docs/66, D1105): the MSIL type is the one the AST lowering gives a
//! declaration of the extern type.  The host members are called by the AST-lowered `main`; `msil-via-tir-e2e.sh` runs it both ways.
package ExternTypesViaTirMsil

extern type Builder = "System.Text.StringBuilder"
extern type Moment = "System.DateTime"
extern type Span = "System.TimeSpan"

record Holder {
  builder: Builder
  at: Moment
}

func pass(b: in Builder): Builder {
  b
}

func keep(b: in Builder, m: in Moment): Holder {
  Holder(builder = b, at = m)
}

func builderOf(h: in Holder): Builder {
  h.builder
}

func momentOf(h: in Holder): Moment {
  h.at
}

func pick(a: in Moment, b: in Moment, first: in Bool): Moment {
  val chosen = if first { a } else { b }
  chosen
}

func gap(s: in Span): Span {
  s
}

func main(): Unit {
  val sb = Builder.new()
  val first = Moment.new(2026, 12, 5)
  val second = Moment.new(2027, 1, 2)
  val h = keep(pass(sb), pick(first, second, false))
  builderOf(h).Append("kept ")
  println(builderOf(h).ToString())
  println(momentOf(h).Year)
  println(gap(Span.new(0, 5, 30)).Minutes)
}

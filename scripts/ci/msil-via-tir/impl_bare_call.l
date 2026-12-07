//! impl_bare_call.l - a bare sibling call inside an `impl` member (`echo(s)` for `self.echo(s)`) whose members write no `self`,
//! lowered from TIR on dotnet (docs/70 phase 4c part 10): the callee's parameters are the ones the AST lowering registered, not
//! the key's arity less the receiver; `msil-via-tir-e2e.sh` runs it both ways.
package ImplBareCallViaTirMsil

interface Svc {
  func echo(s: in String): String
  func viaBareArg(s: in String): String
  func viaTwo(a: in Int, b: in Int): Int
  func pair(a: in Int, b: in Int): Int
  func base(): Int
  func viaZero(): Int
}

record Impl {
  tag: Int
}

impl Svc for Impl {
  func echo(s: in String): String {
    return s + s
  }
  func viaBareArg(s: in String): String {
    echo(s)
  }
  func viaTwo(a: in Int, b: in Int): Int {
    pair(a, b) + pair(b, 1)
  }
  func pair(a: in Int, b: in Int): Int {
    return a * 10 + b
  }
  func base(): Int {
    return 100
  }
  func viaZero(): Int {
    base() + 1
  }
}

func main(): Unit {
  val i = Impl(tag = 1)
  val s: Svc = i
  println(s.viaBareArg("ab"))
  println(s.viaTwo(2, 3))
  println(s.viaZero())
}

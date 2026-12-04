//! xrecords.l - a record declared in the bundled standard library, built and read from TIR on dotnet (docs/70 phase
//! 4c, D963); `msil-via-tir-e2e.sh` runs it both ways.
package XrecordsViaTirMsil

import Std.AnnotationMeta

func render(a: in AnnotationArg): String {
  a.name + "=" + a.value
}

func kindOf(a: in AnnotationArg): String {
  a.kind
}

func make(n: in String): AnnotationArg {
  AnnotationArg(name = n, kind = "string", value = "v")
}

func main(): Unit {
  val a = make("k")
  println(render(a))
  println(kindOf(a))
}

//! hidden.l - a function without `pub` is a hidden export on the JVM (docs/70 phase 4b, D1222): still `public static` under its normal
//! name, so a consumer's specialisation of a carried generic body can call it, and `ACC_SYNTHETIC`, so Java source cannot bind to it.
//! `jvm-via-tir-e2e.sh` reads the flags with `javap` on the AST build and on the via-TIR build.
package Fixtures.HiddenViaTir

import Std.Core
import Std.Console as Console

func helper(n: in Int): Int = n + 1

pub func api(n: in Int): Int = helper(n)

func main(): Unit {
  Console.println(toString(api(1)))
}

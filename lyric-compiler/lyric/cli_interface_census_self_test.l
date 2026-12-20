//! cli_interface_census_self_test.l - the alias renaming of `lyric interface census` (docs/70 phase 5b):
//! several extern types naming one host type compare equal whichever name the item builder picks.
@test_module
package Lyric.CliInterfaceCensusSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Cli as Cli

func twoNames(): List[String] {
  val shapes: List[String] = newList()
  shapes.add("extern type Instant = System.DateTime")
  shapes.add("extern type FileTime = System.DateTime")
  shapes.add("extern type Other = System.Guid")
  shapes
}

test "every name of one host type maps to the smallest of them" {
  val aliases = Cli.externAliases(twoNames())
  match mapGet(aliases, "Instant") {
    case Some(canon) -> assertEqual(canon, "FileTime", "the larger name is renamed")
    case None -> assertTrue(false, "Instant is an alias")
  }
  assertFalse(aliases.containsKey("FileTime"), "the canonical name is not renamed")
  assertFalse(aliases.containsKey("Other"), "a host type with one name has no alias")
}

test "a generic extern type's alias is its name without arguments" {
  val shapes: List[String] = newList()
  shapes.add("extern type Zed[T] = System.Collections.Generic.List`1")
  shapes.add("extern type Abc[T] = System.Collections.Generic.List`1")
  val aliases = Cli.externAliases(shapes)
  match mapGet(aliases, "Zed") {
    case Some(canon) -> assertEqual(canon, "Abc", "arguments are not part of the name")
    case None -> assertTrue(false, "Zed is an alias")
  }
}

test "renaming replaces whole identifiers only" {
  val aliases = Cli.externAliases(twoNames())
  assertEqual(Cli.renameAliases("func now(): Instant", aliases), "func now(): FileTime", "a whole identifier")
  assertEqual(
    Cli.renameAliases("func f(x: InstantX): Instant_", aliases),
    "func f(x: InstantX): Instant_",
    "a longer identifier is left"
  )
  assertEqual(
    Cli.renameAliases("(Instant, Instant)", aliases),
    "(FileTime, FileTime)",
    "every occurrence, through punctuation"
  )
}

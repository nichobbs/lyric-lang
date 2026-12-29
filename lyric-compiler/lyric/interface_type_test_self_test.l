//! interface_type_test_self_test.l — `case x is T` on an interface value picks
//! the implementing type and binds it at `T`, on .NET, the JVM and native
//! (#10480).  Implementers cover the shapes the native backend holds
//! differently: a by-value record, a record with identity and a union.
//!
//!   lyric test lyric-compiler/lyric/interface_type_test_self_test.l
//!   lyric test --target jvm lyric-compiler/lyric/interface_type_test_self_test.l
//!   lyric test --target native lyric-compiler/lyric/interface_type_test_self_test.l
@test_module
package Lyric.InterfaceTypeTestSelfTest

import Std.Core
import Std.Collections
import Std.Testing

interface Shape {
  func name(): String
}

record Tag {
  label: String
}

ref record Counter {
  var count: Int
}

union Light {
  case On(watts: Int)
  case Off
}

record Unused {
}

impl Shape for Tag {
  func name(): String = "tag"
}

impl Shape for Counter {
  func name(): String = "counter"
}

impl Shape for Light {
  func name(): String = "light"
}

func describe(s: in Shape): String {
  match s {
    case t is Tag -> "tag " + t.label
    case c is Counter -> {
      c.count = c.count + 1
      "counter " + toString(c.count)
    }
    case l is Light -> match l {
      case On(w) -> "on " + toString(w)
      case Off -> "off"
    }
    case _ -> "other"
  }
}

func isTag(s: in Shape): Bool {
  match s {
    case _ is Tag -> true
    case _ -> false
  }
}

test "a by-value record implementer is bound with its fields" {
  assertEqual(describe(Tag(label = "a" + "b")), "tag ab", "tag")
  assertTrue(isTag(Tag(label = "x")), "wildcard test")
}

test "a record with identity is bound as the same instance" {
  val c = Counter(count = 1)
  assertEqual(describe(c), "counter 2", "counter")
  assertEqualInt(c.count, 2, "the binding is the instance the interface holds")
  assertFalse(isTag(c), "not a tag")
}

test "a union implementer is matched by its cases" {
  assertEqual(describe(Light.On(watts = 60)), "on 60", "payload")
  assertEqual(describe(Light.Off), "off", "nullary case")
}

test "values taken from a list keep their type" {
  val shapes: List[Shape] = newList()
  shapes.add(Tag(label = "t"))
  shapes.add(Counter(count = 0))
  shapes.add(Light.Off)
  var text = ""
  var i = 0
  while i < 20 {
    for s in shapes {
      text = describe(s)
    }
    i = i + 1
  }
  assertEqual(text, "off", "last")
}

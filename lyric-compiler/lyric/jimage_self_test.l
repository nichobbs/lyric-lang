//! jimage_self_test.l -- tests for `Jvm.Jimage`, the reader of the JDK runtime
//! image `lib/modules` that `Jvm.AutoFfi` resolves JDK classes from when the
//! JDK ships no jmods (JDK 24 and later, JEP 493; Temurin 25).
//!
//! Two kinds of test:
//!
//!   * a 298-byte image built by hand, once little-endian and once big-endian
//!     (the header's magic tells them apart), holding `m.mod/a/B.class` stored
//!     as is, `m.mod/a/C.class` compressed by the `zip` decompressor (a zlib
//!     stream behind the 29-byte compression header), `m.mod/a/D.class` marked
//!     as compressed by `compact-cp`, and the package listing `/packages/a`;
//!   * the runner's own JDK (`JAVA_HOME`), whose real image is read for
//!     `java.lang.Thread`, an interface, a nested class and a class that does
//!     not exist, and whose classes `Jvm.AutoFfi.loadClass` resolves through the
//!     same path.  `JAVA_HOME` must name a JDK; a test that cannot find one
//!     fails instead of passing without checking anything.
//!
//! Run in CI by the "JVM runtime image (jimage) self-test" step of
//! `compiler-self-tests-jvm-b`, on the JDK that job installs.
@test_module
package Lyric.JimageSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.File as File
import Std.Encoding
import Std.Environment as Env
import Std.Testing
import Jvm.AutoFfi
import Jvm.ClassReader
import Jvm.Jimage

// Little-endian: header, redirect and offsets tables, locations, strings, data.
val fixtureLittle: String =
  "dadafeca000001000000000004000000040000003d0000002d000000feffffff02000000fcffffff000000000f000000" +
  "000000002e0000001f000000080110071809200b28003000381100080110071815200b28113042390104000801100718" +
  "22200b28533021380400082410001807200028743000381000006d2e6d6f640061004200636c617373007a6970004300" +
  "636f6d706163742d63700044007061636b6167657300424242422d756e636f6d70726573736564fafafeca2500000000" +
  "0000000401000000000000110000000000000001789c73747276717573f7f0f4f2f6f1f5f30f080c0a0e090d0b8f888c" +
  "721c313200e9f34eb7fafafeca0400000000000000040000000000000017000000000000000158585858000000000100" +
  "00000100000001000000"

val fixtureBig: String =
  "cafedada000100000000000000000004000000040000003d0000002dfffffffe00000002fffffffc000000000000000f" +
  "000000000000002e0000001f080110071809200b28003000381100080110071815200b28113042390104000801100718" +
  "22200b28533021380400082410001807200028743000381000006d2e6d6f640061004200636c617373007a6970004300" +
  "636f6d706163742d63700044007061636b6167657300424242422d756e636f6d70726573736564cafefafa0000000000" +
  "0000250000000000000104000000110000000001789c73747276717573f7f0f4f2f6f1f5f30f080c0a0e090d0b8f888c" +
  "721c313200e9f34eb7cafefafa0000000000000004000000000000000400000017000000000158585858000000000000" +
  "00010000000100000001"

func fixture(little: in Bool): slice[Byte] {
  val hex = if little { fixtureLittle } else { fixtureBig }
  match tryDecodeHex(hex) {
    case Some(bytes) -> bytes
    case None -> panic("the jimage fixture is not hex")
  }
}

func utf8(bytes: in slice[Byte]): String {
  match tryDecodeUtf8(bytes) {
    case Some(s) -> s
    case None -> "<not utf-8>"
  }
}

func classOrEmpty(image: in slice[Byte], name: in String): slice[Byte] {
  match readJimageClass(image, name) {
    case Ok(bytes) -> bytes
    case Err(_) -> encodeUtf8("")
  }
}

func errorOf(image: in slice[Byte], name: in String): String {
  match readJimageClass(image, name) {
    case Ok(_) -> ""
    case Err(why) -> why
  }
}

func checkFixture(little: in Bool, label: in String): Unit {
  val image = fixture(little)
  assertTrue(isJimage(image), label + ": the magic is recognised")
  assertEqual(utf8(classOrEmpty(image, "a/B")), "BBBB-uncompressed", label + ": a stored resource")

  val c = classOrEmpty(image, "a/C")
  assertEqualInt(c.length, 260, label + ": a zip-compressed resource inflates to its size")
  var i = 0
  var same = true
  while i < c.length {
    if c[i].toInt() != 65 + i % 26 {
      same = false
    }
    i = i + 1
  }
  assertTrue(same, label + ": the inflated bytes are the ones that were compressed")

  assertTrue(Str.contains(errorOf(image, "a/D"), "compact-cp"), label + ": an unsupported decompressor is named")
  assertTrue(Str.contains(errorOf(image, "a/Z"), "no resource"), label + ": a class the module lacks")
  assertTrue(Str.contains(errorOf(image, "q/X"), "no module holds the package"), label + ": a package no module holds")
  assertTrue(Str.contains(errorOf(image, "Top"), "no package"), label + ": a name with no package")
}

test "a little-endian image is read: stored, zip-compressed, unsupported and missing resources" {
  checkFixture(true, "little-endian")
}

test "a big-endian image is read the same way" {
  checkFixture(false, "big-endian")
}

test "bytes that are not a jimage, or a jimage cut short, are refused without a panic" {
  val junk = encodeUtf8("this is not a jimage, it is a sentence that is a little long")
  assertFalse(isJimage(junk), "text is not a jimage")
  assertEqual(errorOf(junk, "a/B"), "not a jimage", "reading text")
  val whole = fixture(true)
  val cut = whole.slice(0, 40)
  assertEqual(errorOf(cut, "a/B"), "not a jimage", "an image cut inside its tables")
  val noData = whole.slice(0, whole.length - 20)
  assertTrue(errorOf(noData, "a/C").length > 0, "an image cut inside its data")
}

func runnerImagePath(): String {
  val home = Env.getVarOrDefault("JAVA_HOME", "")
  assertTrue(home.length > 0, "JAVA_HOME names the JDK these tests read")
  home + "/lib/modules"
}

test "the runner's JDK image yields java.lang.Thread with its static startVirtualThread" {
  val image = File.readBytesOrPanic(runnerImagePath())
  assertTrue(isJimage(image), "lib/modules is a jimage")
  match parseClass(classOrEmpty(image, "java/lang/Thread")) {
    case Some(ci) -> {
      assertEqual(ci.binaryName, "java/lang/Thread", "the parsed class")
      var found = false
      for m in ci.methods {
        if m.name == "startVirtualThread" and m.isStatic {
          found = true
        }
      }
      assertTrue(found, "Thread.startVirtualThread is a public static method")
    }
    case None -> assertTrue(false, "java/lang/Thread did not parse")
  }
}

test "the runner's JDK image yields an interface, a nested class and a class of another module" {
  val image = File.readBytesOrPanic(runnerImagePath())
  match parseClass(classOrEmpty(image, "java/lang/Runnable")) {
    case Some(ci) -> assertTrue(ci.isInterface, "Runnable is an interface")
    case None -> assertTrue(false, "java/lang/Runnable did not parse")
  }
  assertTrue(classOrEmpty(image, "java/util/Map$Entry").length > 0, "a nested class is found by its binary name")
  assertTrue(classOrEmpty(image, "java/sql/Connection").length > 0, "a class of java.sql, not java.base")
  assertTrue(errorOf(image, "java/lang/NoSuchClassAnywhere").length > 0, "a class that does not exist")
  assertTrue(errorOf(image, "com/example/NotInTheJdk").length > 0, "a package the JDK does not have")
}

test "AutoFfi resolves JDK classes on the runner's JDK whether or not it ships jmods" {
  val ctx = buildAutoFfiCtx()
  assertTrue(ctx.jdkHome.length > 0, "a JDK runtime image was found through JAVA_HOME")
  match loadClass(ctx, "java.lang.Thread") {
    case Some(ci) -> {
      var found = false
      for m in ci.methods {
        if m.name == "startVirtualThread" {
          found = true
        }
      }
      assertTrue(found, "loadClass(java.lang.Thread) has startVirtualThread")
    }
    case None -> assertTrue(false, "loadClass(java.lang.Thread) found nothing")
  }
  match loadClass(ctx, "java.lang.Math") {
    case Some(ci) -> assertTrue(ci.methods.count > 0, "loadClass(java.lang.Math) has methods")
    case None -> assertTrue(false, "loadClass(java.lang.Math) found nothing")
  }
  match loadClass(ctx, "com.example.NotInTheJdk") {
    case Some(_) -> assertTrue(false, "an unknown class must not resolve")
    case None -> assertTrue(true, "an unknown class does not resolve")
  }
}

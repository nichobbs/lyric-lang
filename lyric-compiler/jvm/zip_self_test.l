//! `Jvm.Zip.buildJar` writes entries that `Std.Zip` reads back unchanged, and
//! compresses them when that is smaller.
@test_module
package Jvm.ZipSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.Zip as Zip
import Jvm.Zip

func repeated(n: in Int): List[Byte] {
  val acc: List[Byte] = newList()
  var i = 0
  while i < n {
    acc.add((i % 7).toByte())
    i = i + 1
  }
  acc
}

test "entries round-trip, compressed only when smaller" {
  val entries: List[Jvm.Zip.ZipEntry] = newList()
  entries.add(Jvm.Zip.ZipEntry(name = "big.class", data = repeated(5000)))
  entries.add(Jvm.Zip.ZipEntry(name = "tiny", data = repeated(1)))
  entries.add(Jvm.Zip.ZipEntry(name = "empty", data = repeated(0)))
  val jar = buildJar(entries).toArray()
  match Zip.readZipDirectory(jar, Zip.defaultZipLimits()) {
    case Err(e) -> panic(Zip.zipErrorMessage(e))
    case Ok(infos) -> {
      assertEqualInt(infos.count, 3, "entry count")
      var i = 0
      while i < infos.count {
        match Zip.readZipEntry(jar, infos[i]) {
          case Err(e) -> panic(Zip.zipErrorMessage(e))
          case Ok(data) -> {
            val expected = entries[i].data
            assertEqualInt(data.length, expected.count, "size")
            var k = 0
            while k < data.length {
              assertEqualInt(data[k].toInt(), expected[k].toInt(), "byte")
              k = k + 1
            }
          }
        }
        i = i + 1
      }
    }
  }
  assertTrue(jar.length < 1000, "large entry is compressed")
}

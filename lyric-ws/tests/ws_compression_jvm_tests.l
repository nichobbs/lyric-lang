//! tests/ws_compression_jvm_tests.l - the permessage-deflate payload codec
//! (D1507, #9366) against `java.util.zip`, an independent DEFLATE
//! implementation: what `Std.Zip.deflateRawSyncFlush` produces is read by Java's
//! `Inflater`, and what Java's `Deflater` produces with a sync flush (the form
//! a browser or any RFC 7692 peer puts on the wire, with dynamic Huffman blocks
//! and stored blocks) is read by `Std.Zip.inflateRawUnterminated`. The loopback tests in
//! `ws_hardening_tests.l` use `Std.Zip` on both ends, so this is the check that
//! the two sides agree with someone else.
@cfg(target = "jvm")
@test_module
package Ws.WsCompressionJvmTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Testing
import Std.Zip

extern type JDeflater = "java.util.zip.Deflater"

extern type JInflater = "java.util.zip.Inflater"

extern type JDeflaterOutputStream = "java.util.zip.DeflaterOutputStream"

extern type JInflaterInputStream = "java.util.zip.InflaterInputStream"

extern type JByteArrayOutputStream = "java.io.ByteArrayOutputStream"

extern type JByteArrayInputStream = "java.io.ByteArrayInputStream"

func tail(): slice[Byte] {
  val t: slice[Byte] = [0.toByte(), 0.toByte(), 255.toByte(), 255.toByte()]
  t
}

func finalEmptyBlock(): slice[Byte] {
  val t: slice[Byte] = [3.toByte(), 0.toByte()]
  t
}

// What a peer sends: raw DEFLATE (no zlib header), one sync flush, the four
// trailing bytes removed.
func javaPayload(data: in slice[Byte]): slice[Byte] {
  val sink = JByteArrayOutputStream.new()
  val deflater = JDeflater.new(6, true)
  val stream = JDeflaterOutputStream.new(sink, deflater, true)
  stream.write(data)
  stream.flush()
  val all = sink.toByteArray()
  val kept: List[Byte] = newList()
  var i = 0
  while i < all.length - 4 {
    kept.add(all[i])
    i = i + 1
  }
  kept.toArray()
}

// Java reads the payload with the tail put back, then a final empty block so its
// stream ends cleanly instead of reporting a truncated input.
func javaInflate(payload: in slice[Byte]): slice[Byte] {
  val src = JByteArrayInputStream.new(payload.concat(tail()).concat(finalEmptyBlock()))
  val stream = JInflaterInputStream.new(src, JInflater.new(true))
  stream.readAllBytes()
}

func sample(kind: in Int, n: in Int): slice[Byte] {
  val acc: List[Byte] = newList()
  var x = 4321
  var i = 0
  while i < n {
    if kind == 0 {
      acc.add((65 + i % 11).toByte())
    } else if kind == 1 {
      x = (x * 75 + 74) % 65537
      acc.add(x.and(255).toByte())
    } else {
      x = (x * 75 + 74) % 65537
      acc.add((97 + x.and(7)).toByte())
    }
    i = i + 1
  }
  acc.toArray()
}

func same(a: in slice[Byte], b: in slice[Byte]): Bool = encodeHex(a) == encodeHex(b)

func check(label: in String, data: in slice[Byte]): Unit {
  assertTrue(same(javaInflate(deflateRawSyncFlush(data)), data), label + ": Java reads Std.Zip.deflateRawSyncFlush")
  match inflateRawUnterminated(javaPayload(data).concat(tail()), data.length + 16) {
    case Ok(b) -> assertTrue(
      same(b, data),
      label + ": Std.Zip.inflateRawUnterminated reads Java's sync-flushed payload"
    )
    case Err(e) -> assertTrue(false, label + ": " + zipErrorMessage(e))
  }
}

test "the payload codec agrees with java.util.zip on empty, short, repetitive, skewed and incompressible data" {
  check("empty", sample(0, 0))
  check("one byte", sample(0, 1))
  check("short", encodeUtf8("Hello"))
  check("repetitive", sample(0, 5000))
  check("skewed alphabet", sample(2, 20000))
  check("incompressible, over one stored block", sample(1, 70000))
}

test "Java's payload for a long repetitive message uses Huffman blocks Std.Zip reads and is bounded by maxOutput" {
  val data = sample(0, 100000)
  val packed = javaPayload(data)
  assertTrue(packed.length < 5000, "Java compressed it: " + packed.length.toString())
  match inflateRawUnterminated(packed.concat(tail()), 1000) {
    case Ok(_) -> assertTrue(false, "the output bound must hold against Java's stream too")
    case Err(_) -> ()
  }
}

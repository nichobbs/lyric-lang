//! jvm/zip.l — Stage B11: minimal ZIP/JAR assembler.
//!
//! Produces a valid ZIP archive from a list of named byte entries.  An entry
//! is DEFLATE-compressed (`Std.Zip.deflate`) when that makes it smaller and
//! STORED otherwise.  Suitable for assembling JARs from class files and text
//! resources (MANIFEST.MF, lyric-contract JSON, native-image JSON configs).
//!
//! ZIP format (PKWARE Application Note §4.3):
//!   - Local file headers + data (one per entry)
//!   - Central directory (one entry per file)
//!   - End of central directory record
//!
//! CRC32 (ISO 3309) is computed via Jvm.Kernel.crc32; all multi-byte integers
//! in ZIP headers are little-endian (unlike class-file big-endian).
package Jvm.Zip

import Std.Core
import Std.Collections
import Std.Zip as Deflate
import Jvm.Kernel

// One file entry to be stored in the JAR.
pub record ZipEntry {
  name: String       // path inside the archive, e.g. "META-INF/MANIFEST.MF"
  data: List[Byte]   // raw (uncompressed) file content
}

// How one entry's bytes are stored: the ZIP method (0 STORED, 8 DEFLATE),
// the bytes written to the archive, and the CRC-32 of the raw content.
record Packed {
  method: Int
  payload: List[Byte]
  checksum: Int
}

func packEntry(ent: in ZipEntry): Packed {
  val checksum = crc32(ent.data)
  val deflated = Deflate.deflate(ent.data.toArray())
  if deflated.length >= ent.data.count {
    return Packed(method = 0, payload = ent.data, checksum = checksum)
  }
  val payload: List[Byte] = newList()
  var i = 0
  while i < deflated.length {
    payload.add(deflated[i])
    i = i + 1
  }
  Packed(method = 8, payload = payload, checksum = checksum)
}

// Encode a String as UTF-8 bytes via the Jvm.Kernel ByteWriter.
// Used for both entry names and text-content entries (MANIFEST.MF, JSON).
pub func stringToUtf8Bytes(s: in String): List[Byte] {
  val w = writerNew()
  writerModifiedUtf8(w, s)
  writerToList(w)
}

// Encode a String as UTF-8 bytes for ZIP local/central headers.
// PKWARE spec §4.4.17.1: paths use standard UTF-8 with flag bit 11 set.
func encodeNameBytes(name: in String): List[Byte] {
  stringToUtf8Bytes(name)
}

// Write one local file header + data.  Returns the byte offset at which
// this entry's local header begins (needed for the central directory).
func writeLocalEntry(w: in ByteWriter, ent: in ZipEntry, nameBytes: in List[Byte], packed: in Packed): Unit {
  val nameLen = nameBytes.count

  writerU4Le(w, 0x04034B50)  // local file header signature PK\x03\x04
  writerU2Le(w, 20)           // version needed: 2.0
  writerU2Le(w, 2048)         // flags: bit 11 = UTF-8 names
  writerU2Le(w, packed.method)
  writerU2Le(w, 0)            // mod time
  writerU2Le(w, 0)            // mod date
  writerU4Le(w, packed.checksum)       // CRC-32
  writerU4Le(w, packed.payload.count)  // compressed size
  writerU4Le(w, ent.data.count)        // uncompressed size
  writerU2Le(w, nameLen)      // file name length
  writerU2Le(w, 0)            // extra field length
  writerByteList(w, nameBytes)
  writerByteList(w, packed.payload)
}

// Write one central directory file header.
func writeCentralEntry(
  w: in ByteWriter,
  ent: in ZipEntry,
  nameBytes: in List[Byte],
  method: in Int,
  compressedSize: in Int,
  checksum: in Int,
  localOffset: in Int,
): Unit {
  val nameLen = nameBytes.count

  writerU4Le(w, 0x02014B50)  // central directory signature PK\x01\x02
  writerU2Le(w, 0)            // version made by
  writerU2Le(w, 20)           // version needed
  writerU2Le(w, 2048)         // flags: UTF-8
  writerU2Le(w, method)
  writerU2Le(w, 0)            // mod time
  writerU2Le(w, 0)            // mod date
  writerU4Le(w, checksum)     // CRC-32
  writerU4Le(w, compressedSize)
  writerU4Le(w, ent.data.count)  // uncompressed size
  writerU2Le(w, nameLen)      // file name length
  writerU2Le(w, 0)            // extra field length
  writerU2Le(w, 0)            // file comment length
  writerU2Le(w, 0)            // disk number start
  writerU2Le(w, 0)            // internal file attributes
  writerU4Le(w, 0)            // external file attributes
  writerU4Le(w, localOffset)  // relative offset of local file header
  writerByteList(w, nameBytes)
}

// Write the end of central directory record.
func writeEndOfCentralDir(w: in ByteWriter, entryCount: in Int, cdOffset: in Int, cdSize: in Int): Unit {
  writerU4Le(w, 0x06054B50)  // EOCD signature PK\x05\x06
  writerU2Le(w, 0)            // disk number
  writerU2Le(w, 0)            // disk with central directory
  writerU2Le(w, entryCount)   // entries on this disk
  writerU2Le(w, entryCount)   // total entries
  writerU4Le(w, cdSize)       // size of central directory
  writerU4Le(w, cdOffset)     // offset of central directory
  writerU2Le(w, 0)            // comment length
}

// Assemble a ZIP/JAR archive from a list of entries.
// Each entry is DEFLATE-compressed when that is smaller, else STORED.
// Name bytes are encoded twice (local + central) to avoid List[List[Byte]],
// which the current emitter does not support.
pub func buildJar(entries: in List[ZipEntry]): List[Byte] {
  val w = writerNew()
  val checksums: List[Int] = newList()
  val methods: List[Int] = newList()
  val sizes: List[Int] = newList()
  val offsets: List[Int] = newList()

  // Pass 1: write local file headers + data.
  var ei = 0
  while ei < entries.count {
    val ent = entries[ei]
    val nameBytes = encodeNameBytes(ent.name)
    val packed = packEntry(ent)
    checksums.add(packed.checksum)
    methods.add(packed.method)
    sizes.add(packed.payload.count)
    offsets.add(writerPos(w))
    writeLocalEntry(w, ent, nameBytes, packed)
    ei = ei + 1
  }

  // Pass 2: write central directory (name bytes recomputed from entry names).
  val cdOffset = writerPos(w)
  var ci = 0
  while ci < entries.count {
    val nameBytes = encodeNameBytes(entries[ci].name)
    val cent = entries[ci]
    writeCentralEntry(w, cent, nameBytes, methods[ci], sizes[ci], checksums[ci], offsets[ci])
    ci = ci + 1
  }
  val cdSize = writerPos(w) - cdOffset

  writeEndOfCentralDir(w, entries.count, cdOffset, cdSize)

  writerToList(w)
}

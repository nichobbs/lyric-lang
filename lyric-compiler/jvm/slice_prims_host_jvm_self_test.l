//! slice_prims_host_jvm_self_test.l - a slice of a scalar crossing to and from a host array on the JVM (D1524, #10187).
//!
//! A slice of an `Int`, `Long`, `Double`, `Float`, `Bool` or `Char` is the host's `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` or
//! `char[]`, and a crossing in either direction is one bulk copy: a host that keeps or writes into the array it was given cannot change the
//! slice, and the array a host hands back is not aliased by the slice made of it.  `java.util.Arrays` is the host: `copyOf` takes and
//! returns an array, `fill` writes into the array it is given, `equals` reads two.  JVM only (the host is the JDK):
//!
//!   lyric test --target jvm lyric-compiler/jvm/slice_prims_host_jvm_self_test.l
@test_module
package Jvm.SlicePrimsHostJvmSelfTest

import Std.Core
import Std.Testing

extern type JArrays = "java.util.Arrays"

// ---- Int ----
func mkInt(): slice[Int] {
  val xs: slice[Int] = [5, 2147483647, (0 - 1)]
  xs
}

test "Int: a slice crosses to a host array and back as a copy" {
  val xs = mkInt()
  val ys: slice[Int] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "5", "first element")
  assertEqual(toString(ys[2]), "-1", "third element")
  val zs: slice[Int] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "2147483647", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Int: a host that writes into its array does not change the slice" {
  val xs = mkInt()
  JArrays.fill(xs, 2147483647)
  assertEqual(toString(xs[0]), "5", "first element after the host wrote")
  assertEqual(toString(xs[2]), "-1", "third element after the host wrote")
}

test "Int: two slices are read by a host method" {
  val xs = mkInt()
  val ys = mkInt()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append(2147483647)
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// ---- Long ----
func mkLong(): slice[Long] {
  val xs: slice[Long] = [5i64, 9000000000i64, (0i64 - 1i64)]
  xs
}

test "Long: a slice crosses to a host array and back as a copy" {
  val xs = mkLong()
  val ys: slice[Long] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "5", "first element")
  assertEqual(toString(ys[2]), "-1", "third element")
  val zs: slice[Long] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "9000000000", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Long: a host that writes into its array does not change the slice" {
  val xs = mkLong()
  JArrays.fill(xs, 9000000000i64)
  assertEqual(toString(xs[0]), "5", "first element after the host wrote")
  assertEqual(toString(xs[2]), "-1", "third element after the host wrote")
}

test "Long: two slices are read by a host method" {
  val xs = mkLong()
  val ys = mkLong()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append(9000000000i64)
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// ---- Double ----
func mkDouble(): slice[Double] {
  val xs: slice[Double] = [1.5, 2.25, 0.5]
  xs
}

test "Double: a slice crosses to a host array and back as a copy" {
  val xs = mkDouble()
  val ys: slice[Double] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "1.5", "first element")
  assertEqual(toString(ys[2]), "0.5", "third element")
  val zs: slice[Double] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "2.25", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Double: a host that writes into its array does not change the slice" {
  val xs = mkDouble()
  JArrays.fill(xs, 2.25)
  assertEqual(toString(xs[0]), "1.5", "first element after the host wrote")
  assertEqual(toString(xs[2]), "0.5", "third element after the host wrote")
}

test "Double: two slices are read by a host method" {
  val xs = mkDouble()
  val ys = mkDouble()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append(2.25)
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// ---- Float ----
func mkFloat(): slice[Float] {
  val xs: slice[Float] = [1.5f32, 2.25f32, 0.5f32]
  xs
}

test "Float: a slice crosses to a host array and back as a copy" {
  val xs = mkFloat()
  val ys: slice[Float] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "1.5", "first element")
  assertEqual(toString(ys[2]), "0.5", "third element")
  val zs: slice[Float] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "2.25", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Float: a host that writes into its array does not change the slice" {
  val xs = mkFloat()
  JArrays.fill(xs, 2.25f32)
  assertEqual(toString(xs[0]), "1.5", "first element after the host wrote")
  assertEqual(toString(xs[2]), "0.5", "third element after the host wrote")
}

test "Float: two slices are read by a host method" {
  val xs = mkFloat()
  val ys = mkFloat()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append(2.25f32)
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// ---- Bool ----
func mkBool(): slice[Bool] {
  val xs: slice[Bool] = [true, false, true]
  xs
}

test "Bool: a slice crosses to a host array and back as a copy" {
  val xs = mkBool()
  val ys: slice[Bool] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "true", "first element")
  assertEqual(toString(ys[2]), "true", "third element")
  val zs: slice[Bool] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "false", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Bool: a host that writes into its array does not change the slice" {
  val xs = mkBool()
  JArrays.fill(xs, false)
  assertEqual(toString(xs[0]), "true", "first element after the host wrote")
  assertEqual(toString(xs[2]), "true", "third element after the host wrote")
}

test "Bool: two slices are read by a host method" {
  val xs = mkBool()
  val ys = mkBool()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append(false)
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// ---- Char ----
func mkChar(): slice[Char] {
  val xs: slice[Char] = ['a', 'b', 'z']
  xs
}

test "Char: a slice crosses to a host array and back as a copy" {
  val xs = mkChar()
  val ys: slice[Char] = JArrays.copyOf(xs, 3)
  assertEqualInt(ys.length, 3, "the host's copy")
  assertEqual(toString(ys[0]), "a", "first element")
  assertEqual(toString(ys[2]), "z", "third element")
  val zs: slice[Char] = JArrays.copyOf(xs, 2)
  assertEqualInt(zs.length, 2, "the host truncated the copy")
  assertEqual(toString(zs[1]), "b", "second element")
  assertEqualInt(xs.length, 3, "the source is unchanged")
}

test "Char: a host that writes into its array does not change the slice" {
  val xs = mkChar()
  JArrays.fill(xs, 'b')
  assertEqual(toString(xs[0]), "a", "first element after the host wrote")
  assertEqual(toString(xs[2]), "z", "third element after the host wrote")
}

test "Char: two slices are read by a host method" {
  val xs = mkChar()
  val ys = mkChar()
  assertTrue(JArrays.equals(xs, ys), "equal contents")
  assertTrue(JArrays.equals(xs, xs.slice(0, 2)) == false, "different lengths")
  val grown = xs.append('b')
  assertTrue(JArrays.equals(xs, grown) == false, "an appended slice differs")
}

// A `Float` slice resolves the host's `float[]` overload, not the `T[]` one (#10216): the copy is padded with the primitive default and an
// overload named only on `float[]` accepts the slice.
test "Float: a slice resolves the float[] overloads of the host" {
  val xs: slice[Float] = [1.5f32, 2.25f32]
  val ys: slice[Float] = JArrays.copyOf(xs, 4)
  assertEqualInt(ys.length, 4, "padded length")
  assertEqual(toString(ys[3]), "0", "padding is the primitive default")
  assertEqualInt(JArrays.hashCode(xs), JArrays.hashCode(ys.slice(0, 2)), "hashCode(float[]) reads the elements")
}

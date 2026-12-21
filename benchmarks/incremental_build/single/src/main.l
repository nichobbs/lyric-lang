package BenchSingle

import Std.Core
import Std.Console as Console

pub func f0(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 1
    k = k + 1
  }
  acc
}

pub func f1(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 2
    k = k + 1
  }
  acc
}

pub func f2(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 3
    k = k + 1
  }
  acc
}

pub func f3(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 4
    k = k + 1
  }
  acc
}

pub func f4(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 5
    k = k + 1
  }
  acc
}

pub func f5(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 6
    k = k + 1
  }
  acc
}

pub func f6(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 7
    k = k + 1
  }
  acc
}

pub func f7(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 8
    k = k + 1
  }
  acc
}

pub func f8(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 9
    k = k + 1
  }
  acc
}

pub func f9(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 10
    k = k + 1
  }
  acc
}

// EDIT-TARGET: the benchmark rewrites this literal between runs.
pub func edited(): Int {
  41
}

pub func main(): Int {
  Console.println("result " + (f0(1) + f9(2) + edited()).toString())
  0
}

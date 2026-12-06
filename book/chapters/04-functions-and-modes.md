# Functions and Parameter Modes

Functions in Lyric carry more information than in most languages. The parameter modes, optional contracts, and return types form a small but precise specification of what a function does — before you read a single line of the body. This chapter covers everything about declaring and using functions, from the basics to closures and lambdas.

By the end you should be comfortable writing and calling functions with `out` and `inout` parameters, returning multiple values via tuples, and using closures as first-class values. We cover `match` briefly here because it appears in control flow, but Chapter 5 goes into pattern matching in depth.

## Basic function declaration

The simplest function looks like this:

```lyric
func add(x: Int, y: Int): Int = x + y
```

When the body is a single expression, use the `= expr` form. For anything more complex, use a block:

```lyric
func greet(name: String): String {
  return "Hello, ${name}!"
}
```

A few things to notice:

**Return types are always required on `pub` functions.** The compiler can often infer the return type of a private function, but anything you export needs an explicit annotation so callers have a stable contract. The convention is to be explicit everywhere — it makes code easier to read at a glance — but for short private helpers inference is reasonable.

**`Unit` means no useful value.** If a function does its work via side effects and returns nothing meaningful, declare `: Unit` or omit the return type entirely (it defaults to `Unit`). A `Unit` function can omit the `return` statement:

```lyric
func logMessage(msg: String): Unit {
  println("[INFO] ${msg}")
  // no return needed
}

// or equivalently
func logMessage(msg: String) {
  println("[INFO] ${msg}")
}
```

`Unit` is not `void`. It is a real type with exactly one value, `()`. You can store it, pass it around, and return it explicitly with `return ()`. This matters for generic code where a type parameter might be instantiated as `Unit`: `Result[Unit, E]`, `Option[Unit]`, `List[Unit]`, a record with a `Unit` field, a parameter `u: in Unit` and a function value of type `(Unit) -> Unit` all work, identically on .NET, the JVM and native. The value prints as `()`.

## Parameter modes: `in`, `out`, `inout`

This is one of Lyric's most visible departures from C#, Java, and Kotlin. Every parameter has a *mode* that declares the relationship between the function and the argument.

### `in` — read-only (the default)

```lyric
func area(r: Double): Double = 3.14159 * r * r

// Explicit `in` is allowed and sometimes written for documentation
func area(r: in Double): Double = 3.14159 * r * r
```

`in` is the default when you write no mode keyword. The function receives the value and cannot mutate it. The compiler may pass small types by value and larger types by reference internally, but from the function's perspective the parameter is read-only. For a record that is not `ref`, that includes its fields: writing a `var` field through an `in` parameter is error `V0038`. A `ref record` is a handle to a mutable object, so an `in` handle can have its fields written; take a value `inout` when the function should change the caller's copy.

### `out` — the function writes it

```lyric
func divmod(n: Int, d: Int, q: out Int, r: out Int) {
  q = n / d
  r = n % d
}
```

An `out` parameter must be assigned on every control-flow path before the function returns. The caller passes a mutable variable; its value before the call is undefined (the compiler will reject reading an `out` parameter before assigning it). This is equivalent to C#'s `out`.

Calling a function with `out` parameters:

```lyric
var quotient: Int
var remainder: Int
divmod(17, 5, quotient, remainder)
// quotient is now 3, remainder is now 2
```

The argument must be a writable l-value — a `var` local, another `out`/`inout` parameter, or a mutable field access (`obj.field`), whatever the parameter's type. You cannot pass an immutable binding (`val`/`let`/`in`), a literal, or a call result to an `out` or `inout` parameter (`T0085`). The argument also has the parameter's own numeric type: an `Int` variable for an `inout Long` is `T0043`, because the callee would write a `Long` back through an `Int` place (an `in` parameter still widens).

### `inout` — read and write

```lyric
func increment(x: inout Int) {
  x = x + 1
}
```

An `inout` parameter enters the function with a value, and the function can read and modify it. The caller passes a mutable variable, and any assignments to the parameter are visible in the caller after the function returns.

```lyric
var counter = 0
increment(counter)   // counter is now 1
increment(counter)   // counter is now 2
```

An element of a fixed-length array is a place too, when the array is a `var`, an `out`/`inout` parameter or a `var` field:

```lyric
var scores: array[3, Int] = [10, 20, 30]
increment(scores[1])          // scores is now [10, 21, 30]
var i = 2
increment(scores[i])          // scores is now [10, 21, 31]
```

### The parameter is the caller's place

An `out` or `inout` parameter does not hold a copy of the caller's variable: it *is* the variable, or the field, for as long as the call runs. A write through the parameter is visible through every other way of reaching the place at once, and a write through another way is visible through the parameter:

```lyric
ref record Cell {
  var f: Int
}

func bump(x: inout Int, c: in Cell) {
  x = x + 1        // writes c.f, since the caller passed it
  c.f = c.f + 1    // and x sees this write
}

val c = Cell(f = 0)
bump(c.f, c)       // c.f is now 2
```

The same holds when one variable is passed to two parameters, when a protected type's member passes its own field on, and when a closure the callee calls writes the caller's `var`. Nothing is copied back when the call returns, so a write made before the callee panics stays made. This is the same on every target (D183); on `--target native` a closure captures a variable's value, so there a closure cannot see a callee's write to a variable it captured.

A lambda that uses an `out` or `inout` parameter of its enclosing function gets the parameter's value, not the caller's place, because the lambda might run after the function has returned. Inside the lambda the parameter cannot be assigned (`T0087`) or passed on to another `out`/`inout` parameter (`T0085`); copy it into a `var` first, or make the assignment outside the lambda.

### Array elements

The index is evaluated once, in its turn among the arguments. Unlike every other place, the element is passed by copy in and copy out: it is read into a temporary once every argument has been evaluated, the function works on the temporary, and the temporary is stored back into the element when the call returns. The array itself is never copied. An element of a `List`, a `Map` or a slice is not a place you can pass this way (`T0085`): copy it into a `var`, pass that, and store it back.

A practical example: swapping two elements of an array in place. A slice is never written in place (chapter 3), so this takes an `array[N, Int]`, whose length `N` the call fills in:

```lyric
func swap[N: Nat](xs: inout array[N, Int], i: Int, j: Int) {
  val tmp = xs[i]
  xs[i] = xs[j]
  xs[j] = tmp
}
```

### `inout` receivers

A method's receiver is its first parameter, `self`, and takes a mode like any other. With `self: inout T` the method can replace the value it was called on, which is how you "mutate" a record that has no `var` fields:

```lyric
record Point {
  x: Int
  y: Int

  func moveBy(self: inout Point, dx: Int, dy: Int) {
    self = Point(x = x + dx, y = y + dy)
  }
}

var p = Point(x = 1, y = 2)
p.moveBy(3, 4)       // p is now Point(x = 4, y = 6)
Point.moveBy(p, 1, 1) // the same method called through its type
```

The receiver is passed by reference, so it must be a place the call can write: a `var`, an `out`/`inout` parameter, or a field path starting at a named binding (`holder.point.moveBy(1, 1)`). An element of an array that is such a place works as well (`points[i].moveBy(1, 1)` for a `var points: array[3, Point]`), passed by copy in and copy out like any array element argument. A `val`, a module-level `val`, a call result, an element of a `List`, `Map` or slice, or another expression is rejected (`T0166`); copy such a value into a `var`, call the method, and store it back. The receiver is evaluated first, before the arguments, and is never copied, even next to a `?` or `await`.

Only `in` and `inout` receivers exist. An `out` receiver is rejected (`T0165`), and so is an `inout` receiver on an interface method or an `impl` method (a call through an interface value has no variable of the implementing type to assign) or on a protected type's member (a protected object is shared, never replaced). Assigning `self` in a method whose receiver is `in` is `T0087`.

A dot-named function can also be declared for a primitive type and called the same two ways: given `func Int.twice(self: in Int): Int = self * 2` and `func Int.inc(self: inout Int)`, `k.twice()` is `Int.twice(k)` and `m.inc()` increments the `var m`. A built-in method of the primitive, such as `toString` or `toLong`, keeps its meaning in method syntax.

The same goes for a type from another package: a package can add `func Bag.extra(self: in Bag): Int` to a `Bag` it imports. A method call, and a call through the type, uses the type's own function when one takes the arguments (when its package declares both a method in its body and a `func Bag.m` of the same name, `b.m()` prefers the body method and `Bag.m(b)` always means the `func Bag.m`), and otherwise an extension from a package your file imports (an extension that duplicates the type's own method could never be called this way, so the compiler warns about it, `T0170`); if two imported packages both declare one, the call is ambiguous (`T0123`) and you name the one you mean through its package, `BLib.Bag.extra(b)`.

A method's other parameters keep their modes however it is called. Given `func Acc.into(self: in Acc, x: inout Int, j: in Int)`, `a.into(y, 3)` writes `y` exactly as `Acc.into(a, y, 3)` does, with positional or named arguments, and an `out`/`inout` parameter of an interface method is passed by reference through an interface value too. An `out`/`inout` `Self` parameter is passed through an interface value on every target; the place must be declared with the interface type. Native also cannot yet pass a variable a closure captures to an `out`/`inout` parameter from inside the closure (`N0024`, #7891), since its closures capture the variable's value; pass a variable declared in the closure, or make the call outside it.

### A note on async functions

Async functions cannot have `out` or `inout` parameters that cross `await` points. If you need to return multiple values from an async function, use a tuple or a record. The reason is subtle but practical: `inout` uses reference semantics, and a reference to a caller's variable across an await point would alias across concurrent operations.

::: sidebar
**Why require explicit parameter modes?** In C# and Java, pass-by-reference is implicit. A `ref` parameter in C# is visible at the call site (`func(ref x)`) but nothing in a function *declaration* tells a reader whether a parameter is mutated, read-only, or both — you have to look at the body. Lyric's modes are in the signature, which means the mode is visible at every call site and in generated documentation. This is especially useful for the proof system: a `requires:` clause on an `in` parameter is a clean precondition because the prover knows the value cannot change during execution. See D004 in the decision log for the full reasoning.
:::

## Return values and multiple returns

For a single value, declare the return type after `:` as usual. For multiple values, use a tuple:

```lyric
func minMax(xs: slice[Int]): (Int, Int) {
  var lo = xs[0]
  var hi = xs[0]
  for x in xs {
    if x < lo { lo = x }
    if x > hi { hi = x }
  }
  return (lo, hi)
}
```

Destructure the result at the call site:

```lyric
val (lo, hi) = minMax(numbers)
println("range: ${toString(lo)} to ${toString(hi)}")
```

When a function returns more than two or three values, a named record is more readable than a tuple. Tuples are positional — `(Int, Int, Int)` does not tell you which is which. A record gives names to the parts:

```lyric
record Stats {
  min: Int
  max: Int
  sum: Int
  count: Int
}

func summarize(xs: slice[Int]): Stats {
  // ...
}

val s = summarize(numbers)
println("avg: ${toString(s.sum / s.count)}")
```

The choice between `out` parameters and tuple returns is mostly stylistic. The idiomatic Lyric style is to return tuples for simple multi-value functions and records when the values have distinct names or when the function is `pub`. `out` parameters are appropriate when the function has a primary return value and a secondary output — like a parser that returns a parsed value *and* an updated position.

## Default and named arguments

A parameter can declare a default, and a call may then leave that argument out. Arguments can also be passed by name, in any order:

```lyric
func connect(host: in String, port: in Int = 5432, retries: in Int = 3): String {
  host + ":" + toString(port) + " x" + toString(retries)
}

record Pool {
  size: Int

  func grow(self: in Pool, step: in Int = 1): Pool {
    Pool(size = self.size + step)
  }
}

func demo(): Unit {
  println(connect("db"))                  // db:5432 x3
  println(connect("db", retries = 5))     // db:5432 x5
  println(connect(port = 1, host = "db")) // db:1 x3
  println(toString(Pool(size = 2).grow().size)) // 3
}
```

The rule is the same for every kind of call — free functions, record and `impl` methods, interface members, protected-type entries: named arguments go to the parameters they name, positional arguments fill the rest in order, and anything still missing takes its default. A generic function's type parameters are inferred the same way, from each argument and the parameter it names: for `func pick[A, B](x: inout A, y: in B): List[B]`, `pick(y = 5000000000, x = a)` is a `List[Long]` whatever the type of `a`. Leaving out a parameter that has no default, naming a parameter that does not exist, or giving a parameter twice (`connect(host = "a", host = "b")`, or `connect("db", host = "x")`, where the positional `"db"` already supplied `host`) is a compile-time error (`T0042`).

Arguments run in the order you write them, not the order of the parameters. The receiver of a method call runs first, then each argument once, left to right, and then the defaults of whatever you left out; the values then go to their parameters. That matters when arguments have side effects:

```lyric
func zero(x: inout Int): Int {
  x = 0
  0
}

func pair(a: in Int, b: in Int): Int {
  a * 10 + b
}

func demoOrder(): Unit {
  var x = 7
  println(toString(pair(b = x, a = zero(x)))) // 7: `b = x` reads 7 before zero(x) runs
}
```

Record and union-case constructors follow the same order, as `.copy` does.

An `out` or `inout` argument passes the variable or field itself, never a copy of it, even when a later argument uses `?` or `await`: in `setTo(x, parse(s)?)`, where `setTo` takes `x: inout Int`, the callee writes `x`. If the `?` returns early, the call never happens, so `x` is left as it was.

A default belongs to the declaration the call resolves through. Calling a method on an interface-typed value uses the interface's defaults; calling it on the concrete type uses the `impl` method's. Declare the same default in both places if the two calls should behave alike; the compiler warns (`T0161`) at an `impl` method parameter whose default differs from the interface's, or where only one of the two has a default.

Defaults work the same when the function comes from a precompiled dependency: the library compiles each default of its public functions and methods, and your call runs that compiled default, even when it reads one of the library's private values. The one exception is a parameter whose type is one of the function's (or its type's) type parameters, such as `items: in List[T] = newList()`: outside the library such an argument must be passed.

When a type has several methods of the same name, an overload that takes exactly the arguments you wrote is preferred over one that would fill the rest from defaults:

```lyric
record Shelf {
  n: Int

  func put(self: in Shelf, label: in String): Int { 1 }
  func put(self: in Shelf, slot: in Int, depth: in Int = 0): Int { 2 }
}

func demoShelf(s: in Shelf): Unit {
  println(toString(s.put("a")))  // 1
  println(toString(s.put(3)))    // 2: put(slot, depth = 0), the only one that accepts an Int
}
```

Free functions and methods of one name that differ in how many parameters they take follow one rule when a call leaves arguments to defaults. A declaration is a candidate when the call fits it (everything the call leaves out has a default, every name it uses is one of the declaration's) and its parameter types accept the arguments. A candidate that the call supplies in full wins; otherwise a name only one candidate declares picks it, and then the one that fills the fewest defaults:

```lyric
func f(x: in Int, y: in Int = 1): Int { x + y }
func f(x: in Int, y: in Int = 10, z: in Int = 100): Int { x + y + z }

func demo(a: in Int): Unit {
  println(toString(f(a)))         // f(x, y = 1): one default, not two
  println(toString(f(a, 2, 3)))   // the second, supplied in full
}
```

If two or more candidates still fill the same number of defaults, the call is ambiguous (`T0200`): name an argument only one of them declares, or pass the parameters of the one you mean. (Candidates fill the same number of defaults only when they take the same number of parameters, which the language already rejects in one package, so this is rare; a method of the type is always preferred to a dot-named function of the same name.)

## Closures and lambdas

Closures are written with `{ params -> body }`:

```lyric
val double = { x: Int -> x * 2 }
val result = double(21)    // 42
```

When the context makes the parameter types clear, you can omit them:

```lyric
val numbers = [1, 2, 3, 4, 5]
val doubled = numbers.map { x -> x * 2 }
val evens = numbers.filter { x -> x % 2 == 0 }
```

Multi-statement closures produce the value of their last expression (no `return` keyword):

```lyric
val process = { x: Int ->
  val y = x * 2
  y + 1      // this is the produced value
}
```

When a function type is expected, the closure also takes its return type, the way a function takes its declared one. The closure's value, and any `return` inside it, widens to that type like a function's return value does:

```lyric
val big: () -> Long = { -> 5 }            // 5 widens to Long
val pick: (Bool) -> Long = { c ->
  if c {
    return 1                               // returns 1 from the closure, as a Long
  }
  2
}
```

A `return` inside a closure always leaves the closure, not the function around it. Narrowing is never implicit, here or anywhere: `val b: () -> Byte = { -> 5 }` is rejected just as `val b: Byte = 5` is; write `5u8`.

### Parameters that nothing fixes

A lambda bound to a name with no annotation, `val f = { x -> false }`, has no expected function type, so the type of `x` is nothing the compiler can know. It is the error `T0231`. Annotate the parameter, `val f = { x: Int -> false }`, or the binding, `val f: (Int) -> Bool = { x -> false }`. A lambda passed to a function, returned, or stored in a typed field takes its parameter types from that function type and needs no annotation.

### Trailing lambda syntax

When the last parameter of a function is a closure, you can move it outside the parentheses. This is how collection methods read naturally:

```lyric
// These are identical
val doubled = numbers.map({ x -> x * 2 })
val doubled = numbers.map { x -> x * 2 }

// No parens needed when the closure is the only argument
val doubled = numbers.map { x -> x * 2 }
```

### Bare parenthesised lambda literals

For lambdas passed as an ordinary (non-trailing) call argument, a parenthesised parameter list immediately followed by `->` also works directly, without the `{ }` wrapper — as long as every parameter is a bare identifier:

```lyric
val sums = pairs.map((a, b) -> a + b)
val total = numbers.fold(0, (acc, x) -> acc + x)
val greet = () -> "hello"
```

`(a, b) -> a + b` and `{ a, b -> a + b }` are the same lambda. A parenthesised group that isn't immediately followed by `->`, or whose elements aren't all bare identifiers, is parsed as a tuple or parenthesised expression as usual.

### Closures as first-class values

Closures are values. You can store them in variables, pass them to functions, and return them from functions:

```lyric
func makeAdder(n: Int): {Int -> Int} {
  return { x -> x + n }
}

val addFive = makeAdder(5)
val result = addFive(3)    // 8
```

The type `{Int -> Int}` is the type of a closure that takes an `Int` and returns an `Int`. For a closure taking two parameters: `{Int, Int -> Bool}`.

### Named functions as values

A named function can be used anywhere a function value is expected, without wrapping it in a lambda. That includes functions from other packages, however you spell the name:

```lyric
import Text.Format
import Text.Format.{pad}

record Formatter {
  apply: (String, Int) -> String
}

val a = Formatter(apply = pad)                  // bare, selectively imported
val b = Formatter(apply = Format.pad)           // through the package's last segment
val c = Formatter(apply = Text.Format.pad)      // full package path
```

Each reference means the same function a call to that name would reach. A function from another package can be referenced this way when it is non-generic, not `async`, and takes only `in` parameters; for anything else, write the lambda yourself (`{ s: String, n: Int -> pad(s, n) }`). If the package overloads the name, the compiler asks you to write the lambda, since a bare reference can't say which overload you mean.

Calling a function value checks its arguments just like a direct call, numeric widening included: passing an `Int` where the function takes a `Long` works, and the function receives a `Long`. The same holds for the unsigned chain and for a `Float` passed where the function takes a `Double`.

### Capture semantics

Closures capture from their enclosing scope. The rule is:

- `val` bindings are captured by value — a snapshot of the value at the time the closure is created.
- `var` bindings are captured by reference — the closure sees the current value whenever it runs.

```lyric
var count = 0
val increment = { count = count + 1 }
increment()   // count is 1
increment()   // count is 2
```

Capturing `var` bindings across an async boundary requires explicit synchronisation (covered in Chapter 10 on concurrency). The compiler will tell you if you attempt to do this without the right primitives.

## Operator precedence

Lyric's precedence table is based on Swift's, with several deliberate changes. The full table, from highest to lowest binding:

| Level | Operators | Associativity |
|---|---|---|
| postfix | `f(x)`, `a[i]`, `.field`, `?` | left |
| prefix | `-x`, `not x`, `&x` | right |
| range | `..`, `..=` | non-associative |
| multiplicative | `*`, `/`, `%` | left |
| additive | `+`, `-` | left |
| nil-coalescing | `??` | right |
| comparison | `==`, `!=`, `<`, `<=`, `>`, `>=` | non-associative |
| logical-and | `and` | left |
| logical-or | `or`, `xor` | left |
| assignment | `=`, `+=`, `-=`, `*=`, `/=`, `%=` | right |

Three things differ from what you might expect coming from C, Java, or Kotlin.

**No bitwise operators.** There are no `&`, `|`, `^`, `<<`, `>>` operators. Use method calls instead: `.and()`, `.or()`, `.xor()`, `.shl()`, `.shr()`. This sidesteps the C-family precedence confusion where `x & 0xFF == 0` parses as `x & (0xFF == 0)` rather than `(x & 0xFF) == 0`.

**Chained comparisons are a parse error.** `a < b < c` is not `(a < b) < c`; it is a compile error. Write `a < b and b < c`. Comparison operators do not associate with each other.

**`??` is right-associative.** `a ?? b ?? c` is `a ?? (b ?? c)` — the rightmost fallback applies first if all the left-hand values are absent. This is the natural reading: try `a`, fall back to `b`, fall back to `c`.

**`?` is postfix.** The error-propagation operator binds tighter than everything except field access and indexing. `f(x)?.field` parses as `(f(x)?)`.field`.

## Control flow

### `if` as an expression

`if`/`else` produces a value:

```lyric
val label = if score >= 60 then "pass" else "fail"
```

Both branches must produce the same type — the compiler unifies them and reports an error if they disagree. A branch that diverges (`return`, `throw`, `break`, `continue`, or `panic`) has the bottom type `Never` and is absorbed, so it never forces a mismatch: `if c { x } else { return d }` is typed by its `then` branch. If you only write `if` without `else`, the expression produces `Unit`, which is fine for a statement but will cause a type error if you try to use the value. (In *statement* position, where the value is discarded, a branch that ends in a `Unit`-typed statement makes the whole `if` `Unit` — the branches are not required to agree.)

For the statement form you are more likely to write the block form:

```lyric
if score >= 60 {
  println("pass")
} else {
  println("fail")
}
```

There is no ternary `?:` operator. The `if expr then a else b` form is the equivalent.

### `while` and `for`

`while` is the standard loop:

```lyric
var i = 0
while i < 10 {
  println(toString(i))
  i = i + 1
}
```

There is no `do...while`. For a loop that always executes the body at least once, use:

```lyric
while true {
  val input = readLine()
  if input == "quit" { break }
  process(input)
}
```

`for` iterates over any value that implements the `Iterable` interface, including ranges:

```lyric
// Iterate over a half-open range [0, n)
for i in 0 ..< n {
  println(toString(i))
}

// Iterate over a closed range [0, n]
for i in 0 ..= n {
  println(toString(i))
}

// Iterate over a collection
for item in inventory {
  println(item.name)
}
```

### `break`, `continue`, and labelled loops

`break` exits the innermost loop; `continue` skips to the next iteration. Both accept a label to target an outer loop:

```lyric
outer: for row in matrix {
  for cell in row {
    if cell == target {
      break outer    // exits both loops
    }
  }
}
```

Labels are written as `name:` immediately before the loop keyword. They are only needed when breaking out of nested loops — the vast majority of loops do not need labels.

A label must name a loop that encloses the `break` or `continue`, and a nested loop cannot reuse an outer loop's label; the compiler reports **T0130** and **T0131** for these. A `defer` inside any loop the jump leaves still runs. A lambda or `defer` body cannot jump to a loop outside it.

A `defer` or `finally` block cannot `return` either: it runs while the function is already being left, and a `return` there would replace that exit, swallowing a panic or the value another `return` was about to produce. The compiler reports **T0234**; compute the value before the `defer` or `try` and return it after. The same holds for `?`, which is an early return in operator form: `e?` inside a `defer` or `finally` block is **T0234** too, so match the `Result` or `Option` explicitly there, or compute it before the `defer` or `try` and use `?` after. A `return` or `?` in a lambda declared inside the block belongs to the lambda and is fine.

## Error propagation with `?`

Chapter 7 covers error handling fully. Here is the short version so you can read code that uses it.

The `?` operator on a `Result[T, E]` value either unwraps the `Ok` side or returns `Err` from the enclosing function:

```lyric
func processAge(raw: String): Result[Age, ParseError] {
  val n = tryParseInt(raw)?     // returns Err[ParseError] early if parse fails
  return Age.tryFrom(n)?        // returns Err[ParseError] if n is out of range
}
```

If `tryParseInt(raw)` returns `Err(e)`, the `?` immediately returns `Err(e)` from `processAge`. Execution does not continue to the next line. The enclosing function must declare a `Result` return type that is compatible with the error type; the compiler rejects `?` in a function that returns a plain value.

`?` also works on nullable types (`T?`): if the value is `None`, the enclosing function returns `None`.

## Exercises

1. Write `func clamp(value: inout Int, lo: Int, hi: Int)` that modifies `value` in place to be within `[lo, hi]`. Call it from `main` and print the value before and after to confirm the change.

2. Write a function with an `out` parameter that has two control-flow paths, and deliberately leave one path without assigning the `out` parameter. What error does the compiler produce?

3. The `map` function on `slice[T]` takes a closure. Write a function `applyAll(xs: slice[Int], fs: slice[{Int -> Int}]): slice[Int]` that applies each function in `fs` in sequence to each element of `xs`, collecting the results. (This verifies that closures work as first-class values stored in a slice.)

4. Rewrite `divmod` to return a tuple `(Int, Int)` instead of using `out` parameters. Which style do you find more readable for this particular case? When would you prefer one over the other?

5. `a < b and b < c` is the idiomatic Lyric range check. Write a function `inBounds(x: Int, lo: Int, hi: Int): Bool` that returns whether `x` is in `[lo, hi]`. Then try writing `lo <= x <= hi` in the body instead — what does the compiler say?

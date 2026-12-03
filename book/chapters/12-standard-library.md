# The Standard Library

Lyric ships a curated standard library that covers the runtime needs of application development without exposing the full .NET BCL surface. The design goal is a library you can use without surprises: predictable error handling, no hidden exceptions, and a consistent interface story for anything that touches the outside world.

A thread you will notice running through the library is that anything involving I/O — files, HTTP, time — is expressed as an interface rather than a concrete type where a swappable implementation matters, e.g. `Std.Http`'s `HttpClient` interface. This is not incidental. It is what makes tests easy: inject the real implementation in production, inject a stub in tests. Chapter 15 covers the testing infrastructure; this chapter covers the library itself.

The stdlib is separate from the compiler and versioned independently. Every `pub` item carries a `@stable` or `@experimental` annotation. If something is marked `@experimental`, expect its shape to change before v1.0.

## §12.1 How the stdlib is structured

The standard library lives in `stdlib/std/`. Each module is a `.l` file; you import a module with `import Std.X`, where `X` is the module name. The compiler locates the source file, compiles it on demand, and links the produced assembly into your output.

Here is the full module inventory:

| Module | Contents |
|--------|----------|
| `Std.Core` | `Result`, `Option`, built-in ops — always implicitly available for `println` etc. |
| `Std.Core.Proof` | Proof-only lemmas and quantifier helpers for `@proof_required` modules |
| `Std.String` | `trim`, `split`, `join`, case conversion, `substring`, `startsWith`, `endsWith`, `indexOfFrom`, `StringBuilder` |
| `Std.Parse` | `tryParseInt`, `tryParseLong`, `tryParseDouble`, `tryParseBool` |
| `Std.Format` | `toHexString`, `formatFixed`, `zeroPad`, `padLeft`, `padRight` |
| `Std.Char` | `isLetter`, `isDigit`, `isWhiteSpace`, `toUpper`, `toLower`, `digitValue`, `toInt`, `fromInt`, `tryFromInt` |
| `Std.Errors` | `ParseError`, `IOError`, `HttpError` |
| `Std.File` | `readText`, `writeText`, `readBytes`, `writeBytes`, `fileExists`, `createDir` |
| `Std.Console` | `print`, `println`, `error`, `readLine`, `readAll`; `openStdinReader`, `readStdin`, `readStdinWithin` (raw stdin bytes with a bounded wait) |
| `Std.Directory` | `exists`, `create`, `createRecursive`, `enumerate`, `enumerateFiles`, `delete` |
| `Std.Path` | Pure path helpers: `join`, `joinWithin` (rejects absolute, drive-qualified and `..` components, for untrusted input), `extension`, `basename`, `dirname`, `isAbsolute` |
| `Std.Environment` | `getVar`, `getVarOrDefault`, `setVar`, `args`, `exitCode`, `isWindows` |
| `Std.Process` | `run`, `runChecked`, `runCapture`, `runCaptureWithInput`, `ProcessResult`; long-lived piped children: `spawnPiped`, `pipedReadLine`, `pipedReadLineWithin` (bounded wait), `pipedWriteLine`, `pipedKill`; raw bytes for self-framing protocols: `pipedReadBytes`, `pipedReadBytesWithin`, `pipedWriteBytes` (mixable with the line reads) |
| `Std.App` | Application entry: `run(main: func Unit): Int`, `withConfig`, `Config` |
| `Std.Log` | Structured logging: `LogLevel`, `Logger` interface, `debug`, `info`, `warn`, `error` |
| `Std.Logging` *(service library — not in `stdlib/std/`)* | Named loggers with six levels, structured fields, JSON output, aspect templates — chapter 23; provided by the `lyric-logging` package, not the built-in stdlib |
| `Std.Stream` | `ByteReader`, `ByteWriter`, `TextReader`, `TextWriter`, `Closable` |
| `Std.Collections` | `List[T]`, `Map[K, V]` |
| `Std.Set` | `Set[T]`, `setContains`, `setAdd`, `setRemove`, `setUnion`, `setIntersection` |
| `Std.Sort` | `sort[T](xs, cmp)`, `sortInts`, `sortLongs`, `sortStrings`; `isAscendingInts`/`isAscendingLongs`/`isAscendingStrings` |
| `Std.Iter` | `map`, `filter`, `fold`, `find`, `take`, `drop` over slices |
| `Std.Math` | `absDouble`, `sqrt`, `pow`, `minPairDouble`, `maxPairDouble`, `floor`, `ceiling` |
| `Std.Linalg` | `Vec2`, `Vec3`, `Vec4`, `Quat`, `Mat3`, `Mat4`, `Rgba8`: by-value `Float` records for graphics (column-major, right-handed, 0-to-1 depth) with `dot`, `cross`, `mul`, `inverse`, `lookAt`, `perspective` |
| `Std.Random` | seeded RNG: `makeRandom`, `nextInt`, `nextDouble` |
| `Std.SecureRandom` | CSPRNG: `secureNextInt`, `secureNextIntRange`, `secureGetBytes` |
| `Std.Hash` | SHA-512: `sha512OfBytes(slice[Byte]) -> String`, `sha512OfFile(path) -> Result[String, String]`; raw SHA-256 `sha256Digest`; `hmacSha256(key, message) -> slice[Byte]` and `constantTimeEquals(a, b)` for comparing MAC tags |
| `Std.Ed25519` | Ed25519 signatures (RFC 8032) in pure Lyric on every target: `ed25519PublicKey(seed)`, `ed25519Sign(seed, message)`, `ed25519Verify(publicKey, message, signature)`; the private key is a 32-byte seed from `secureGetBytes(32)`, and verification is strict (canonical encodings, no small-order keys) |
| `Std.Zip` | Zip archives, raw DEFLATE and gzip (RFC 1952, with a bounded output) in pure Lyric on every target: `readZipDirectory` and `readZipEntry` (hostile input checked: bounds, `ZipLimits`, CRC-32), `readPrefixedZipDirectory` for an archive behind a prefix such as a JDK `.jmod`, `writeZip` (deterministic), `inflate`, `deflate`, `gzipEncode`, `gzipDecode`, `crc32` |
| `Std.Encoding` | `encodeBase64`, `tryDecodeBase64`, `encodeHex`, `encodeUtf8` |
| `Std.Uuid` | `Uuid`, `newUuid`, `nilUuid`, `uuidToString`, `parseUuidOpt` |
| `Std.Time` | `Instant`, `Duration`, `now`, ISO 8601 parsing |
| `Std.Json` | `toJson`, `fromJson` for `@generate(Json)` types |
| `Std.JsonValue` | A JSON tree you can build, read and write on dotnet and the JVM: `JsonValue`, `parseValue`, `writeValue`, `writeValueIndented`, `getField`, `getString` |
| `Std.JsonRpc` | JSON-RPC 2.0 peer over any transport: `RpcPeer`, `newPeer`, `runLoop`, `call`, `callWithin`, `notify`, `setServeDuringCall`, `RpcHandler`, `RpcTransport`, the standard error codes |
| `Std.JsonRpc.Stdio` | JSON-RPC framings over stdin and stdout: `newNdjsonTransport` (one message per line, as MCP uses) and `newContentLengthTransport` (as LSP uses); the same framings to a child process: `newNdjsonTransportOverProcess`, `newContentLengthTransportOverProcess` |
| `Std.AnnotationMeta` | Read the annotations written on `config { }` fields back at runtime, on dotnet and the JVM: `fieldsWithAnnotation`, `allAnnotatedFields`, `AnnotatedField`, `namedArg`, `positionalArg` |
| `Std.ConfigOverride` | Give a `config { }` field its value from code, before the block is first read, without writing it to the process environment (dotnet and JVM): `setConfigOverride`, `clearConfigOverride`, `getConfigOverride`. See Chapter 21 |
| `Std.PluginSign` | Plugin artifact signatures (Chapter 33, D248): `TrustedKey`, `parsePublicKey`, `formatPublicKey`, `publicKeyId`, `signArtifact`, `writePluginSignature`, `verifyArtifact`, `SignatureProblem`, `signatureProblemCode` |
| `Std.PluginCatalogue` | Per-application plugin catalogues (Chapter 33): `CatalogueSource`, `updateCatalogue`, `loadFollowedCatalogue`, `catalogueTrust`, `installPlugin`, `CatalogueError`, `catalogueErrorCode`, and the authoring functions behind `lyric plugin catalogue` |
| `Std.Plugin` | The plugin runtime (Chapter 33): `PluginHost`, `newPluginHost`, `PluginHostConfig`, `TrustPolicy`, `trustKeys`, `trustKeysAllowingUnsigned`, `discoverPlugins`, `GrantPolicy`, `GrantAllRequested`, `CapabilityProvider`, `CallError`, `BoundaryError`, `boundaryErrorMessage`, `stopAllPlugins`, `revokeCapability`, `openProtocolSession`, `protocolProcess`, `closeProtocolSession`, `callCapabilityAs`, `openProtocolPlugin`; the plugin side (`runPlugin`, `callHost`) is what generated code calls |
| `Std.Http` | HTTP client and server primitives |
| `Std.TcpHost` | Raw TCP and server-side TLS transport on dotnet, the JVM and native: `hostListen`, `hostAccept`, `hostConnect`, `hostRead`, `hostWrite`, `hostSetIoTimeout`, `hostShutdown`, `hostClose`, `hostUpgradeServerTls`; the transport under `Std.HttpServer` and `lyric-ws`. See §12.8.1 |
| `Std.Rest` | Typed REST client built on `Std.Http` (`RestClient`, `RestAuth`, `RestError`) |
| `Std.Testing` | `expect`, `expectEq`, `expectErr`, `fail` |
| `Std.Testing.Property` | Property-based testing: `forAllInt`, `forAllBool`, `forAllDouble` |
| `Std.Testing.Snapshot` | `snapshot(label, actual)`, `snapshotMatch` |
| `Std.Testing.Mocking` | `StubCounter`, `makeStubCounter`, `stubCounterIncrement` |
| `Std.BuildInfo` | `BuildInfo` build-metadata record; the compiler synthesizes `buildInfo(): BuildInfo` into any file that imports it (docs/60 §9.2) |

The `Std.Core` module is special: `println`, `panic`, `assert`, `toString`, and a few others are codegen builtins — the compiler emits calls to them directly, so they are available without an explicit import. Everything else in the table requires an explicit `import`.

## §12.2 `Std.Core` — Result, Option, and the builtins

`Result[T, E]` and `Option[T]` are the backbone of Lyric's error handling and optional-value story. Both are always in scope; you do not need to import them. The key operations on `Result`:

```lyric
import Std.Core

val r: Result[Int, String] = Ok(value = 42)
val doubled   = mapResult(r, { v -> v * 2 })           // Result[Int, String]
val mapped    = mapResultErr(r, { e -> e.length })      // Result[Int, Int]
val flattened = andThenResult(r, { v -> Ok(value = v + 1) })  // Result[Int, String]
val orDefault = unwrapResultOr(r, 0)                   // Int
```

`mapResult` transforms the success value, `mapResultErr` transforms the error value, `andThenResult` chains a fallible operation. `unwrapResultOr` extracts the value or returns a default if the result is `Err`. If you want to propagate an error rather than handle it, the `?` operator does that:

```lyric
func doWork(): Result[Int, String] {
  val x = riskyOperation()?      // returns Err early if riskyOperation fails
  return Ok(value = x + 1)
}
```

`Option` works analogously:

```lyric
import Std.Core

val opt: Option[String] = Some(value = "hello")
val upper    = mapOption(opt, { s -> s.toUpper() })    // Option[String]
val fallback = unwrapOr(opt, "default")                // String
val found    = isSome(opt)                             // Bool
```

The codegen builtins available without any import:

- `println(s: String)` — write to stdout with a trailing newline
- `panic(msg: String)` — raise a `Bug` immediately; no recovery
- `assert(cond: Bool, msg: String)` — panic if `cond` is false
- `toString(x)` — produce a `String` representation of any value
- `format1(template, a)` through `format4(template, a, b, c, d)` — substitute each argument, stringified as `toString` does, for its `{0}`, `{1}`, ... placeholder; `{{` and `}}` are literal braces, an unused argument is ignored, and a placeholder with no argument or a stray brace panics. Identical on every target; `Std.String.formatArgs(template, args)` does the same for any number of `String` arguments
- `default()` — zero-initialise a value for the contextual type; useful when a `var` needs an initial sentinel

For anything beyond these, you reach for the specific `Std` module.

## §12.3 `Std.String`

```lyric
import Std.String

val parts   = split("a,b,c", ",")           // slice[String]: ["a", "b", "c"]
val joined  = join(" | ", parts)            // "a | b | c"
val trimmed = trim("  hello  ")             // "hello"
val upper   = toUpper("hello")              // "HELLO"
val sub     = substring("hello", 1, 3)      // "el"
val starts  = startsWith("hello", "he")     // true
val ends    = endsWith("hello", "lo")       // true
```

`split` and `join` are counterparts: `split` takes a string and a separator, `join` takes a separator and a `slice[String]`. `substring(s, start, end)` follows the half-open convention (`start` inclusive, `end` exclusive) — the same convention slices use everywhere in Lyric. Indices out of range produce a `Bug`, not a silently truncated result, so validate before calling if the inputs are not known at compile time.

`Std.String` also exports `toLower`, `contains`, `replace`, and `padLeft`/`padRight`. The full API is in `stdlib/std/string.l`.

Searching (`indexOf`, `lastIndexOf`, `indexOfFrom`, `contains`, `startsWith`, `endsWith`) compares UTF-16 code units exactly (ordinal; byte offsets on `--target native`), the same on every target and regardless of the machine's locale. Case conversion (`toUpper`, `toLower`, and the `Std.Char` equivalents) is locale-neutral too: `"I".toLower()` is `"i"` even on a machine set to Turkish.

Concatenating with `+` copies both strings, so building a result piece by piece in a loop gets quadratically slower as the result grows. Use a `StringBuilder` instead, and `indexOfFrom` to scan forward without re-slicing:

```lyric
import Std.String

val sb = StringBuilder.new()
var pos = 0
var more = true
while more {
  match indexOfFrom(csv, ",", pos) {
    case Some(i) -> {
      sb.append(csv.substring(pos, i - pos))
      sb.appendChar(';')
      pos = i + 1
    }
    case None -> {
      sb.append(csv.substring(pos, csv.length - pos))
      more = false
    }
  }
}
val semis = sb.toString()                  // "a;b;c" for csv = "a,b,c"
```

`join` and `joinList` are built on the same builder, so they are linear in the total length.

A `Char` is one BMP scalar value: U+0000 to U+FFFF, excluding the surrogate range U+D800 to U+DFFF. `Std.Char.fromInt(n)` requires such a value and panics with a precondition violation otherwise; `tryFromInt(n)` returns `None` instead. A character outside the BMP, such as an emoji, has no `Char` yet: the language has decided that `Char` becomes a full Unicode scalar value (U+0000 to U+10FFFF) on every target (D221, #8225), and until that lands the BMP rule applies. A `char` returned by a .NET or JDK call is checked too: a surrogate half panics rather than becoming a `Char`. Build its text with `Std.Encoding.codepointToString(cp)`, which accepts any scalar value up to U+10FFFF:

```lyric
import Std.Char
import Std.Encoding

val e = Std.Char.fromInt(233)             // 'é'
val none = tryFromInt(55296)              // None: U+D800 is a surrogate
val grin = codepointToString(128512)      // "😀", U+1F600
```

Because an emoji is two UTF-16 code units and neither half is a `Char`, indexing a string never hands you half of one. `s[i]` gives the `Char` at code-unit index `i` and fails — like an out-of-range index — when the unit there is a surrogate half. Pick the view that fits the job:

```lyric
import Std.String

val s = "a😀"
val a = s[0]                               // 'a'
val unit = s.codeUnitAt(1)                 // 55357 (0xD83D): the raw UTF-16 unit
val cp = codePointAt(s, 1)                 // 128512: the whole scalar value
val cps = codePoints(s)                    // [97, 128512]
val safe = charAt(s, 1)                    // None: no Char starts there
```

A `String` is not iterable — `for c in s` is a compile error — so walk its characters with `for cp in codePoints(s)`. A scanner that looks for ASCII delimiters in arbitrary text can use `charAtOrReplacement(s, i)`, which reads a surrogate half as U+FFFD, and copy the text between delimiters with `substring`, which keeps emoji intact. `n.toChar()` is checked the same way: it fails on a surrogate or out-of-range value, and `tryFromInt(n)` is the non-panicking form.

## §12.4 `Std.Collections`

```lyric
import Std.Core
import Std.Collections

func main(): Unit {
  val list: List[String] = newList()
  list.add("alpha")
  list.add("beta")
  list.add(0, "first")                        // insert at an index: first, alpha, beta
  println(toString(list.count))               // 3
  println(list[1])                            // alpha

  val m: Map[String, Int] = newMap()
  m.add("age", 30)
  m.add("age", 31)                            // an existing key is replaced
  val age    = mapGet(m, "age")               // Option[Int]
  val exists = m.containsKey("age")           // Bool
  println(toString(exists))                   // true
}
```

`List[T]` is a growable list backed by .NET's `List<T>`. `Map[K, V]` is a hash map backed by `Dictionary<K, V>`. Both support `for x in collection` iteration.

You can leave a local built by `newList()` or `newMap()` unannotated. Its element types then come from how the function uses it. The first typed position it reaches decides: a parameter, the return type (`Ok(value = xs)` in a function returning `Result[List[Item], String]`), or a record field. When nothing like that is typed, the elements it is given decide (`xs.add(item)`, `m.add(key, value)`). If its uses disagree, or say nothing, annotate it: `val xs: List[Item] = newList()`. An unannotated `val o = None`, `val r = Ok(2)` or `val t = (None, 5)` works the same way, and so does a tuple literal you match on directly: in `match (None, 5) { case (o, n) -> addOpt(o, n) }` the use of `o` types the `None` (language reference §4.3). A name you bind to a nested tuple counts too: after `val (inner, n) = ((None, 1), 2)`, passing `inner` as an `(Option[Int], Int)` types the `None`. A list literal also needs no annotation when its elements between them fix its element type: `[Some(1), None]` is a `slice[Option[Int]]`, and `[Ok(1), Err("e")]` a `slice[Result[Int, String]]`.

`mapGet(m, key)` returns `Option[Int]`, not a nullable value and not a thrown exception. You pattern-match on it:

```lyric
match mapGet(m, "age") {
  case Some(v) -> println(format1("age is {0}", toString(v)))
  case None    -> println("key not found")
}
```

`List[T]` also has `removeAt(index)`, `remove(item)` (by value), `contains(item)`, `indexOf(item)`, and `toArray()` for converting to a `slice[T]`; `xs[i]` reads an element. `m.add(key, value)` and `m[key] = value` both insert or replace, on every target.

::: sidebar
**Why not immutable collections by default?** The decision log entry D038 frames the stdlib as evolving toward native Lyric implementations with verifiable invariants. `List[T]` and `Map[K, V]` are the mutable BCL-backed forms, which are the right default for most application code. `Std.Collections.Persistent` (below) ships the immutable, non-mutating variant for code that wants persistence.
:::

### `Std.Collections.Persistent`

`Std.Collections.Persistent` provides a persistent (immutable, non-mutating) linked list, `PersistentList[T]`: every "modifying" function (`plistCons`, `plistInsert`, `plistDelete`, ...) returns a new list and leaves its input untouched. A derived list shares the part of the original it keeps rather than copying it, so deriving is cheap:

```lyric
import Std.Collections.Persistent

val empty: PersistentList[Int] = plistEmpty()
val a = plistCons(3, plistCons(2, plistCons(1, empty)))   // [3, 2, 1]
val b = plistCons(0, a)                                    // [0, 3, 2, 1], shares a
// `a` is unchanged — deriving `b` never mutates it.
println(toString(plistLength(a)))                          // 3
println(toString(plistLength(b)))                          // 4
```

`plistCons`, `plistHead`, `plistTail`, `plistLength` and `plistIsEmpty` are O(1). `plistLookup`, `plistInsert` and `plistDelete` are O(index): they copy only the nodes before the index. `plistToList`/`plistFromList` convert to and from `Std.Collections.List[T]` in O(n). Use a `slice[T]` when you need O(1) indexed access (D-progress-980).

Pure Lyric, no BCL/JDK extern boundary, so the List and Map ops work identically on `--target dotnet`, `--target jvm` and `--target native`, and contracts/proofs apply throughout, per D038.

The same module also ships a persistent `Map[K, V]` (#6570), following the same bare-value representation: a `PersistentMap[K, V]` is a bare `slice[MapEntry[K, V]]` — a persistent association list, keyed by a caller-supplied equality predicate rather than a hash or ordering (Lyric has no generic `Eq`/`Ord` interface to dispatch on):

```lyric
import Std.Collections
import Std.Collections.Persistent

func intEq(a: in Int, b: in Int): Bool { a == b }

val empty: slice[MapEntry[Int, String]] = []
val m1 = pmapInsert(empty, 1, "one", intEq)
val m2 = pmapInsert(m1, 2, "two", intEq)
// `m1` is unchanged — deriving `m2` never mutates it.
match pmapLookup(m2, 1, intEq) {
  case Some(v) -> println(v)   // "one"
  case None -> println("missing")
}
println(toString(pmapSize(m2)))   // 2
```

`pmapSize`/`pmapIsEmpty` are O(1); `pmapLookup`/`pmapContainsKey`/`pmapInsert`/`pmapDelete` are O(n) — this is a naive-but-correct v1 (a persistent association list), not a balanced BST, matching the "reasonable complexity" bar the original #684 issue asked for. `pmapInsert` replaces an existing key's value in place, keeping its position, rather than growing the map; `pmapDelete` of a missing key is a documented no-op. `pmapToList`/`pmapFromList` convert to and from a `List[MapEntry[K, V]]`.

`PersistentMap` is verified on **both `--target dotnet` and `--target jvm`**: building it originally surfaced a self-hosted JVM backend generics-erasure gap (issue #6708) — reading a field off an element indexed out of a generic function's returned `List[MapEntry[K, V]]` failed to compile — now fixed, alongside the two self-hosted **MSIL** backend bugs building it also found and fixed (issues #6568 and #6569, all three fixed in the same lineage as `PersistentMap` shipped; see the module's header doc comment, `lyric-stdlib/std/collections_persistent.l`, for the full detail). `PersistentList[T]` above was unaffected throughout and stays verified on both targets.

`PersistentSet[T]` remains an unshipped stretch goal.

## §12.5 `Std.Time`

```lyric
import Std.Time

val now: Instant = SystemClock.now()
val later = now.plusSeconds(30)
val diff: Duration = Duration.between(now, later)
println(toString(diff.seconds()))           // 30

val parsed    = Instant.fromIso8601("2026-04-29T00:00:00Z")?
val formatted = parsed.toIso8601()
```

`Instant` represents a point in time as an opaque value; you do not construct one from raw numbers. `Duration` has `seconds()`, `millis()`, and `nanos()` accessors. `Duration.between(a, b)` is always non-negative — it returns the absolute difference; if `a` is after `b`, the result is still positive.

`Instant.fromIso8601` returns `Result[Instant, ParseError]`. The `?` propagates the error if parsing fails. If you are parsing user input, you will always want to handle the `Err` case explicitly.

`fromEpochMillis(n)` and `fromEpochSeconds(n)` accept the range every target can represent, about 292 years either side of 1970. A value outside it is a precondition violation. For untrusted input, use `tryFromEpochMillis`/`tryFromEpochSeconds`, which return `None` instead. The `Duration` constructors (`millis`, `seconds`, `minutes`, `hours`, `days`) likewise reject `NaN` and magnitudes beyond that range.

The `Clock` interface is what testability depends on:

```lyric
pub interface Clock {
  func now(): Instant
}
```

Your service takes a `clock: in Clock` parameter. In production you pass `SystemClock`. In a test you pass a `ClockStub` that returns a fixed instant. Chapter 15 shows the full pattern; the point here is that the interface exists in `Std.Time` and `SystemClock` implements it — you do not need to write the interface yourself.

## §12.6 `Std.File`

```lyric
import Std.File

match writeText("/tmp/output.txt", "hello from Lyric") {
  case Ok(_)  -> println("written")
  case Err(e) -> println(format1("error: {0}", toString(e)))
}

match readText("/tmp/output.txt") {
  case Ok(text) -> println(text)
  case Err(e)   -> println(format1("read error: {0}", toString(e)))
}

val exists = fileExists("/tmp/output.txt")   // Bool, not Result
```

Binary files use `readBytes(path): Result[slice[Byte], IOError]` and `writeBytes(path, bytes: slice[Byte]): Result[Unit, IOError]`. Both work on `slice[Byte]`, the fixed-size buffer form, so a file read and written back never passes through a growable `List[Byte]`. If you build bytes up incrementally in a `List[Byte]`, call `.toArray()` when you hand them to `writeBytes`.

Every operation that can fail returns `Result`. `fileExists` is the exception: it returns `Bool` directly, because a check that says "the file was there when I asked" is already racy, and wrapping it in `Result` would invite code that treats `Err` as "the file doesn't exist" when `Err` actually means "the OS refused to answer."

`realPath(path): Result[String, IOError]` returns the canonical absolute path, with every symbolic link resolved and no `.` or `..` left. It fails with `FileNotFound` for a missing path or a dangling link and with `IoError` for a link cycle. To check that a path really lies under a directory, resolve both with `realPath` and compare the results: a lexical test such as `Std.Path.joinWithin` cannot see a link inside the directory that points outside it.

Path strings are unchecked at compile time. The compiler does not know whether `/tmp/output.txt` is a valid path on the target system. If you are constructing paths from user input, validate them before passing them in.

::: note
**Note:** `Std.File` is a Lyric wrapper around `System.IO.File`. Its `@axiom` block is in `stdlib/std/file.l`. If you are calling it in a `@proof_required` module, the prover will trust the axiom contracts and not check them. Chapter 13 explains what that means and when it matters.
:::

## §12.7 JSON with `@generate`

`@generate(Json)` generates `toJson` and `fromJson` at compile time. No reflection, no runtime type inspection — the serializer is source-generated and AOT-compatible.

```lyric
import Std.Core

@generate(Json)
pub exposed record Order {
  id:          String
  customerId:  String
  totalCents:  Long
  items:       slice[String]
}

func main(): Unit {
  val order = Order(
    id          = "ord-1",
    customerId  = "cust-42",
    totalCents  = 1500,
    items       = ["item-a", "item-b"]
  )

  val json = Order.toJson(order)
  println(json)

  match Order.fromJson(json) {
    case Ok(parsed) -> println(format1("id: {0}", parsed.id))
    case Err(_)     -> println("parse error")
  }
}
```

`toJson` is a static method on the type, not a method on an instance — `Order.toJson(order)`, not `order.toJson()`. This is because the compiler generates the function into the type's namespace, and calling it as a static makes the generated nature explicit.

Nested records work if each nested type is also `@generate(Json)`. The derived `fromJson` cannot decode `Option[T]`, `Result[T, E]`, tuple or `Float` fields: the compiler reports D0002 and decoding that record always fails, so give such a type a hand-written `fromJson` or restructure the field. Slices of primitives and slices of `@generate(Json)` records both work. What does not work: `Map[K, V]` with non-`String` keys (JSON object keys must be strings), `opaque` types (their representation is not visible), and types with `inout` or `out` fields (those are parameter modes, not field modifiers).

`fromJson` parses the body once. Each generated type also gets `fromJsonElement(elem: JsonElement): Result[T, String]`, which decodes from an element of a document you already hold, and nested records and slice elements are decoded that way, straight from their child elements. A document you parse yourself is yours to dispose:

```lyric
val doc = parseJson(body)
defer { disposeJson(doc) }
match Order.fromJsonElement(getProperty(rootElement(doc), "order")) {
  case Ok(parsed) -> println(parsed.id)
  case Err(e)     -> println("bad order: " + e)
}
```

If you write `fromJson` yourself, the generated `fromJsonElement` hands the element's text to your `fromJson`, so records that nest your type still use your decoder.

If you need to serialise an opaque type across a boundary, the idiomatic pattern is to project it to an `exposed record` first, then derive JSON on the exposed form. Example 5 in `docs/02-worked-examples.md` shows this pattern with `RawConfig` and `AppConfig`.

### A JSON tree: `Std.JsonValue`

`@generate(Json)` maps JSON to and from your own types. When the shape is
not fixed, or you are building a message field by field, use the value
model in `Std.JsonValue`. It works the same on dotnet and the JVM (native
is tracked in #7856), and it
parses strictly: RFC 8259 only, with no comments, leading zeros or bare
control characters, and a nesting limit of 128 by default.

```lyric
import Std.Core
import Std.Collections
import Std.JsonValue

func main(): Unit {
  val fields: List[JsonField] = newList()
  fields.add(JsonField(name = "id", value = JString(value = "ord-1")))
  fields.add(JsonField(name = "total", value = JInt(value = 1500)))
  val order = JObject(fields = fields)
  println(writeValue(order))            // {"id":"ord-1","total":1500}
  println(writeValueIndented(order, 2)) // one field per line

  match parseValue("{\"id\": \"ord-2\", \"total\": 99}") {
    case Ok(v) -> match getString(v, "id") {
      case Some(id) -> println("id: " + id)
      case None -> println("no id")
    }
    case Err(e) -> println("bad JSON: " + JsonParseError.message(e))
  }
}
```

An integral number in the `Long` range is `JInt`; a fraction, an exponent
or a larger integer is `JFloat`. `writeValue` keeps the case: a whole-number
`JFloat` is written with a fraction (`2.0`, not `2`), so it reads back as a
`JFloat` on every target. Object fields keep their order, and a
duplicate key is kept, with the accessors reading the last one.

### Config-field annotations at runtime: `Std.AnnotationMeta`

The compiler records every annotation written on a `config { }` field in a
small document embedded in the compiled program. `Std.AnnotationMeta` reads it
back, so a library can find the fields that carry its own annotation without
reflection. Arguments come back as the text the source wrote, tagged with their
kind; nothing is evaluated.

```lyric
import Std.Core
import Std.Collections
import Std.AnnotationMeta

config Database {
  @secretsManager("my-service/prod", key = "dbPassword")
  password: String
}

func secretNames(): List[String] {
  val names: List[String] = newList()
  match fieldsWithAnnotation("secretsManager") {
    case Ok(fields) -> {
      var i = 0
      while i < fields.count {
        match positionalArg(fields[i], 0) {
          case Some(name) -> names.add(name)
          case None -> ()
        }
        i = i + 1
      }
    }
    case Err(e) -> panic(errorMessage(e))
  }
  names
}
```

An annotation nobody used gives `Ok` with an empty list. The native backend does
not embed this metadata yet, so there every query returns `Unsupported`.

### JSON-RPC: `Std.JsonRpc`

`Std.JsonRpc` is a JSON-RPC 2.0 peer built on `Std.JsonValue`. JSON-RPC has
no client or server side: an `RpcPeer` answers incoming requests with your
`RpcHandler` and sends its own with `call` and `notify`, over any
`RpcTransport`. `Std.JsonRpc.Stdio` supplies the two framings used over
stdin and stdout: one message per line (`newNdjsonTransport`, as MCP uses)
and `Content-Length` headers (`newContentLengthTransport`, as LSP uses).

```lyric
import Std.Core
import Std.JsonValue
import Std.JsonRpc
import Std.JsonRpc.Stdio

record PingHandler {
  reply: String
}

impl RpcHandler for PingHandler {
  func onRequest(method: in String, params: in Option[JsonValue]): Result[JsonValue, RpcError] {
    if method == "ping" {
      Ok(value = JString(value = self.reply))
    } else {
      Err(error = RpcError(code = methodNotFound, message = "unknown method: " + method, data = None))
    }
  }

  func onNotification(method: in String, params: in Option[JsonValue]): Unit {
  }
}

func main(): Int {
  var peer = newPeer(newNdjsonTransport(), PingHandler(reply = "pong"))
  match runLoop(peer) {
    case Ok(_) -> 0
    case Err(e) -> {
      println("rpc: " + e)
      1
    }
  }
}
```

`runLoop` answers each request until stdin closes. A panic in a handler
becomes an `internalError` response rather than ending the loop. Every
`call` waits at most the peer's call timeout (60 seconds unless set with
`newPeerWithTimeout`), and `callWithin` takes a timeout per call, so a peer
that never answers fails the call with `requestTimedOut` instead of blocking
it. While a `call` waits, requests the other side sends are queued for
`runLoop`; `setServeDuringCall(peer, true)` answers them inside the call
instead, which a client needs when the other side replies only after a
request of its own (an LSP server sending `workspace/applyEdit` before it
answers `workspace/executeCommand`).

To speak JSON-RPC to a child process instead, such as a language server,
spawn it with `Std.Process.spawnPiped` and build the transport over it:

```lyric
match spawnPiped("my-language-server", newList()) {
  case Ok(child) -> {
    var peer = newPeer(newContentLengthTransportOverProcess(child), PingHandler(reply = "pong"))
    val answer = call(peer, "initialize", None)
    // ...
    pipedCloseStdin(child)
  }
  case Err(e) -> println("spawn failed: " + IOError.message(e))
}
```

The transport reads the child's stdout with `pipedReadBytes` and writes each
framed message to its stdin with `pipedWriteBytes`, as UTF-8, so the
`Content-Length` count matches the bytes on the wire and no newline is added
after a body. `send` returns the write error if the child has gone. Closing
the transport does not touch the process: you decide when to close its
stdin, wait for it or kill it. `pipedReadLine` and `pipedReadBytes` draw from
one buffer of the child's stdout, so a program may read a line-oriented
banner first and hand the rest of the stream to the transport.

`@generate` is not limited to built-in generators. Chapter 30 covers how to write and publish your own source generator package so that consumers can annotate their types with `@generate(YourPkg.Name)` and receive whatever code your generator emits.

## §12.8 `Std.Http`

The HTTP module is interface-based. You inject it the same way you inject `Clock`:

```lyric
import Std.Http

pub interface HttpClient {
  async func get(url: in String): Result[HttpResponse, HttpError]
  async func post(url: in String, body: in String): Result[HttpResponse, HttpError]
}
```

`HttpResponse` has a `statusCode: Int` and a `body: String`. `HttpError` is defined in `Std.Errors`.

The real `HttpClient` implementation wraps `System.Net.Http.HttpClient`. In production you wire it through your `wire` block. In tests you inject a stub that returns canned responses. Chapter 13 covers the FFI aspect of this wrapping; Chapter 15 covers the test stub pattern.

A request that needs its own method, headers or body is built step by step and sent with `sendAsync` (or `client.send`). `withJsonBody` and `withTextBody` attach UTF-8 text; `withBytesBody` attaches a `slice[Byte]` that is sent byte for byte, with the content type exactly as you write it, which is what an upload of an image, an archive or any other binary payload needs:

```lyric
import Std.Http

async func upload(url: in Url, png: in slice[Byte], token: in String): Result[HttpResponse, HttpError] {
  val withBody = withBytesBody(request(PUT, url), "image/png", png)?
  val signed = withHeader(withBody, "Authorization", "Bearer " + token)?
  return await sendAsync(signed)
}
```

`withBytesBody` returns a `Result` because the content type is a header: an empty one, or one with a control character, is `InvalidHeader`. The request keeps a reference to the slice rather than a copy, so leave it unmodified until the request has been sent. `retry` resends a byte body like any other.

On the response, `bodyBytes()` reads the body as bytes, `header(name)` looks one header up, and `headerNames()` lists the names of all of them, for the case where you have to discover headers by prefix (`x-amz-meta-*`, `x-ratelimit-*`) instead of asking for one by name. Compare the names case-insensitively: HTTP/2 always delivers them in lowercase.

For custom transport configuration (redirect policy, Unix sockets, which work on `--target dotnet` and `--target jvm` but speak HTTP/1.1 only on the JVM, HTTP version), build a client with `HttpClientBuilder` instead of the plain factory functions:

```lyric
val client = HttpClientBuilder.new().withRedirects(5).withHttpVersion(Http11).build()
```

`HttpVersion` has three cases: `Http2` (the default on both targets — h2-or-lower negotiated via ALPN over TLS, falling back to HTTP/1.1; a plaintext `http://` connection has no ALPN to negotiate with and always stays HTTP/1.1), `Http11` (pins the connection to HTTP/1.1 exactly), and `Http3` (reserved — neither target can speak it yet, so a client built with `Http3` fails every request with a typed `ConnectionFailed` rather than refusing to build). Call `response.negotiatedVersion()` to see which version a given response actually used. Note that the h2-or-lower default is a deliberate behavior change on the .NET target (previously HTTP/1.1-only) made to match the JVM's existing JDK default — it only changes behavior against HTTPS peers that advertise h2.

A send given a `CancellationToken` (`sendWithCancel`, `sendWithCancelAsync`, `getWithCancelAsync` and the `*WithTimeoutAsync` wrappers) ends with `HttpError.Timeout(url, durationMs)` when the deadline of `makeCancelSourceTimeout` passes, whichever stage the send had reached (name lookup, connect, TLS, request, response headers or body), and `isCancelled(token)` is true by then on every target. A timeout means the request may or may not have been applied; a refused or unreachable connection stays `ConnectionFailed` (it was not). On `--target dotnet` the BCL does not say why a token was cancelled, so any cancellation that ends a send reads as `Timeout`; the JVM and native targets keep an explicit `cancelSource` as `ConnectionFailed` with a message naming the cancellation. A send without a token has no deadline of its own. A deadline never fires early on any target: the token reads as cancelled only once the requested milliseconds have elapsed on the monotonic clock, and `delay` and `runWithin` likewise never end before theirs.

`HttpClientBuilder` also carries the client-side TLS configuration surface (`Std.Tls`, backed by the PEM-only `Certificate`/`Identity` types):

```lyric
import Std.Http
import Std.Tls

val ca = match Certificate.fromPemFile("/etc/ssl/internal-ca.pem") { case Ok(c) -> c case Err(e) -> panic(TlsError.message(e)) }
val client = HttpClientBuilder.new().withCaCertificate(ca).withMinTlsVersion(Tls13).build()
```

`withCaCertificate` adds `ca` as an ADDITIONAL trust root alongside the platform trust store — the common "internal CA plus public internet" case. `withExclusiveCaCertificate` REPLACES the platform store entirely instead — the service-mesh case where a peer's certificate is signed by a private CA and public-internet trust should not apply at all; the two have distinct names precisely so the more dangerous semantics is visible at the call site. `withClientIdentity` presents an `Identity` (certificate plus private key) for mutual TLS. `withMinTlsVersion` sets the floor protocol version (`Tls12` or `Tls13`; there is no way to go lower). `build()` stays infallible even with TLS options configured — all fallible work (PEM parsing) already happened at `Certificate`/`Identity` construction time.

A `Certificate` carries every certificate of the PEM text it is loaded from, so a CA bundle (a `ca-bundle.crt`, the file `SSL_CERT_FILE` names) loads as one value and every certificate in it is a trust root for `withCaCertificate`, `withExclusiveCaCertificate` and a server's `TlsServerConfig.clientCa`, the same on `--target dotnet`, `--target jvm` and `--target native` (before, dotnet and the JVM used only the first). Comments, blank lines and PEM blocks with another label are skipped; a certificate that is malformed or unterminated is `PemMalformed` naming its position ("certificate 2 of 3: ..."), never silently dropped. An `Identity` is a leaf certificate with its key: the first certificate of its PEM text is the leaf, and any further ones (a chain file's intermediates) are ignored.

`withInsecureSkipVerify()` disables certificate verification, but only when paired with an environment variable — this is the **dual-key insecure policy**: calling `withInsecureSkipVerify()` in code is not enough by itself. The environment variable `LYRIC_TLS_ALLOW_INSECURE` must also be set to `"1"` at `build()` time:

| `withInsecureSkipVerify()` in code | `LYRIC_TLS_ALLOW_INSECURE=1` in env | Effect |
|---|---|---|
| no | no | Verification enabled (secure default) |
| no | yes | Verification enabled — the env var alone is a no-op |
| yes | no | Verification enabled, plus a one-time stderr warning naming the missing variable |
| yes | yes | Verification disabled for this client only |

The rationale: keeping `withInsecureSkipVerify()` in code during development, with the environment variable set locally, and simply not setting it in production, makes the deployment secure by dropping one environment variable — no rebuild, no code change. Never use this in production. `tlsConfigSupported()` reports whether the current compilation target's kernel can honor these options at all — it returns `true` on both `--target dotnet` and `--target jvm`, since both targets ship real TLS wiring (a hypothetical future target lacking it would still have `build()` succeed, with every request through the resulting client failing with a typed error instead of connecting without the configured options).

On `--target jvm` these options lower to a `java.security.KeyStore` fed to a `javax.net.ssl.TrustManagerFactory`/`KeyManagerFactory`/`SSLContext` rather than the .NET target's certificate-validation callback (`java.net.http.HttpClient` has no such callback to install) — `withCaCertificate`'s additive trust is a merged `KeyStore` (the configured CA plus every certificate the platform's own default trust manager accepts); `withExclusiveCaCertificate`'s exclusive trust is a `KeyStore` holding only the configured CA. One behavior differs from the table above on this target specifically: `java.net.http.HttpClient` enforces its own hostname verification unconditionally, with no public API to disable it — so `withInsecureSkipVerify()` on `--target jvm` disables chain/CA verification only, never hostname matching, which is *stricter* than the policy the table describes, not a gap.

There is also a server-side surface in `Std.Http` for handling inbound requests, but it is `@experimental` and its shape is still being settled. For production HTTP service code, the current recommendation is to use the `Std.Http.HttpClient` interface for outbound calls and the `lyric-web` library (`Web` package) for server-side routing and handler dispatch — see chapter 24.

### §12.8.1 `Std.TcpHost` — the transport under the servers

`Std.TcpHost` is the byte transport the pure-Lyric servers (`Std.HttpServer`, `lyric-ws`) sit on. It has the same `host*` functions on `--target dotnet`, `--target jvm` and `--target native`, and every one returns `Result[_, TcpError]`: an SDK exception never escapes.

```lyric
import Std.TcpHost

match hostListen("127.0.0.1", 0) {
  case Err(e) -> println(TcpError.message(e))
  case Ok(listener) -> {
    match hostAccept(listener) {
      case Err(_) -> ()
      case Ok(conn) -> {
        hostSetIoTimeout(conn, 30000)       // each blocking read or write: 30 s of inactivity
        match hostRead(conn, 4096) {         // blocks for the first byte; empty slice = peer closed
          case Ok(bytes) -> { val _ = hostWrite(conn, bytes); () }
          case Err(_) -> ()
        }
        hostClose(conn)
      }
    }
  }
}
```

- `hostRead(conn, maxBytes)` blocks until at least one byte has arrived, returns what is available up to `maxBytes`, and returns an empty slice at end of stream. Reads on one connection must not run concurrently, and nor must writes.
- `hostSetIoTimeout(conn, ms)` bounds each blocking read and write by `ms` of inactivity (`0` = none); an expired one is `Err(TransportFailed(...))`. On the JVM a write is bounded by one shared watchdog, and a write of at most 64 KiB must complete within the limit as a whole (larger writes get a fresh window per 64 KiB chunk); a timed-out write closes the connection.
- `hostShutdown(conn)` ends a read or write blocked on `conn` from another thread without releasing it; the owner still calls `hostClose`. Use it to stop a server's connections.
- `hostStopListener(listener)` ends a blocked `hostAccept` with `Err(AcceptFailed(...))`.
- `hostPrepareServerTls` / `hostUpgradeServerTlsPrepared` terminate TLS (ALPN `h2` then `http/1.1`, optional mutual TLS) on an accepted connection; `hostAlpn` reports the negotiated protocol.

## §12.9 `Std.Rest`

`Std.Rest` is a typed REST client built on top of `Std.Http`.  Where `Std.Http`
gives you request/response primitives, `Std.Rest` gives you a stateful
`RestClient` that holds a base URL and an authentication strategy so you
don't have to thread them through every call.

```lyric
import Std.Rest

func main(): Unit {
  val client = RestClient.create("https://api.example.com")
  val authed = RestClient.withAuth(client, Bearer(token = "my-token"))

  match await RestClient.get(authed, "/users/1") {
    case Err(e) -> println("error: " + RestError.message(e))
    case Ok(response) ->
      match RestClient.isSuccess(response) {
        case false -> println("non-2xx: " + RestClient.statusCode(response))
        case true ->
          match await RestClient.jsonString(response, "name") {
            case Err(e) -> println("deserialize error: " + RestError.message(e))
            case Ok(name) -> println("name: " + name)
          }
      }
  }
}
```

`RestAuth` is an enum with four cases:

| Case | Header emitted |
|---|---|
| `None_` | (none) |
| `Bearer(token)` | `Authorization: Bearer <token>` |
| `Basic(credentials)` | `Authorization: Basic <base64>` |
| `ApiKey(headerName, headerValue)` | `<headerName>: <headerValue>` |

`RestError` extends `HttpError` with a `Deserialize` case for JSON body
failures.  All failures are data; no exceptions escape the module boundary.

### Generating clients from OpenAPI specs

`lyric openapi` reads an OpenAPI 3.x JSON spec and writes a typed `.l` file
whose methods delegate to `Std.Rest`:

```
lyric openapi petstore.json -o src/petstore_client.l
```

The generated file contains:
- One `pub record` per named object schema in the spec.
- A `<SpecTitle>Client` opaque type with `create`, `default`, and `withAuth`.
- One `pub async func` per operation, with path parameters interpolated into
  the URL and query parameters appended.
- Per-field scalar accessors for flat object response schemas.

Use `--client-name` and `--package` to override the derived names when the
spec title would produce an unwieldy identifier.  YAML input is not yet
supported; convert to JSON first.

## Exercises

1. Write a program that reads a comma-separated list of names from a file, splits on `,`, trims each name, converts to uppercase, and writes the results back out, one per line.

2. Build a `Map[String, Int]` word-frequency counter: read a string, split on spaces, and count how many times each word appears. Print each word and its count.

3. Write a function that takes a `slice[Order]` (from §12.7) and serialises each to JSON, then assembles a JSON array string. Do not call a JSON array function — build the array by joining the individual `Order.toJson` results with `,` and wrapping in `[` and `]`.

4. The `Clock` interface allows dependency injection. Write a function `isExpired(createdAt: in Instant, ttl: in Duration, clock: in Clock): Bool` and call it once with `SystemClock` and once with a stub that returns a fixed `Instant` you control. Observe that the function's behaviour is fully determined by its inputs when the clock is injected.

5. `Std.Iter` provides `filter` and `map` over slices. Rewrite the word counter from exercise 2 using `filter` to exclude empty strings before counting, and `fold` to accumulate the map. Compare the result to the imperative version.

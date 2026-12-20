# Chapter 14: The JVM Target

Lyric defaults to .NET, but it also targets the JVM. `lyric build --target jvm` compiles your package to a standard `.jar` file. When fully shipped, that JAR will run on any Java 21-compatible runtime (Java 22 or later when it calls a C library through `@library`, §13.10), publish to Maven Central, and be depended on by plain Java, Kotlin, or Scala projects without any adapter. Conversely, Lyric code running on the JVM will be able to depend on Maven packages through the `[maven]` table in `lyric.toml`.

The JVM target runs on Java 21 and later, and CI and the release builds use **Java 25 LTS**. Prefer it: Java 21.0.13.1 (Temurin and the distribution builds alike) crashes intermittently in the JVM's virtual-thread machinery under the server tests (about 1 run in 50 to 100), and Java 25.0.5 did not in several hundred runs (D1013).

The two targets share the same language, the same type system, the same contracts, and the same standard library surface. What differs is the output format and the platform-specific kernel that implements I/O and other runtime services. Switching targets is a compiler flag, not a code change — unless your code imports platform-specific `extern` packages.

::: note
**JVM status.** `lyric build --target jvm` is production-ready for the package shapes covered in this chapter. Maven dependency resolution (`[maven]` table in `lyric.toml`), `module-path.txt` generation, async generators with `await` in their bodies, `lyric run --target jvm`, `lyric bench --target jvm`, GraalVM native-image binaries (`lyric build --release --aot --target jvm`, §14.6), and the `func main(args: slice[String]): Int` entry point (argv forwarded; the `Int` return becomes the process exit code via `System.exit`) are all implemented.
:::

## §14.1 Building for the JVM

```sh
lyric build --target jvm <file.l>         # single file
lyric build --target jvm --manifest lyric.toml  # manifest-driven
```

The output is a plain `.jar` file. Lyric JARs are standard JARs — they have a `META-INF/MANIFEST.MF`, `.class` files, and can be placed on any Java classpath. The `MANIFEST.MF` carries Lyric-specific headers that the build driver uses to identify them:

```
Main-Class: lyric.account.Account$Funcs    (only on executable packages)
Lyric-Lang-Version: 0.1.0
Lyric-Package-Name: Account
Lyric-Package-SemVer: 1.2.0
Lyric-Manifest-SHA256: <hash>
```

The Lyric build driver looks for `Lyric-Lang-Version` when scanning JARs on the module path; no custom extension is needed (D060).

### §14.1.1 JPMS module identity

Every Lyric JAR is also a JPMS module (Java Platform Module System). The module name is `lyric.<package>` in lowercase, where the Lyric package name is lowercased dot-by-dot:

| Lyric package | JPMS module name        |
|---------------|-------------------------|
| `Account`     | `lyric.account`         |
| `Money.Cents` | `lyric.money.cents`     |
| `Std.Core`    | `lyric.std.core`        |

The `module-info.class` in the JAR lists every public Lyric type's namespace in `exports` directives, and every Lyric dependency as a `requires` directive. Internal types live in non-exported sub-namespaces and are unreachable across module boundaries.

### §14.1.2 Running a JVM build

For a package with `func main(): Unit`:

```sh
java --module-path "$(cat bin/module-path.txt):bin/account.jar" \
     --module lyric.account/lyric.account.Account$Funcs
```

`lyric build --target jvm` writes `bin/module-path.txt` alongside the output JAR when Maven dependencies were restored (i.e. `target/restore/jvm-classpath.txt` exists and contains at least one path). The file contains the colon-separated paths of all Maven (non-Lyric) JARs; Lyric path-dependency packages are separate Lyric-compiled JARs and are not listed here. `$(cat …)` expands the file inline because `--module-path` expects a colon-separated list, not a file reference. For packages with no `[maven]` entries, `module-path.txt` is not written and `--module-path` can be omitted or reference only the output JAR.

For a self-contained executable JAR with `Main-Class` set:

```sh
java -jar target/build/account.jar
```

## §14.2 What the output looks like from Java

Every `pub` type and `pub func` in a Lyric package is visible from Java. The naming follows a consistent pattern: the package's class namespace is `lyric.<package>.*` (lowercased), and the Lyric type name is preserved in UpperCamelCase.

### §14.2.1 Type mapping

| Lyric type   | Java type                  | Notes                                    |
|--------------|----------------------------|------------------------------------------|
| `Bool`       | `boolean` / `Boolean`      | boxed in generic position                |
| `Byte`       | JVM `int` in arithmetic    | unsigned 0–255; `byte` only at storage   |
| `Int`        | `int` / `Integer`          |                                          |
| `Long`       | `long` / `Long`            |                                          |
| `Float`      | `float` / `Float`          |                                          |
| `Double`     | `double` / `Double`        |                                          |
| `Char`       | `char`                     | always a BMP scalar; see §14.2.2         |
| `String`     | `java.lang.String`         |                                          |
| `Unit`       | `void` / `java.lang.Void`  | `Void` in generic position               |
| `record T`   | Java record `T`            | `equals`, `hashCode`, `toString` auto-generated |
| `opaque T`   | final class `T` (no accessors) | construction guarded by module boundary |
| `union U`    | sealed interface `U`       | each `case C` is a record `implements U` |
| `List[T]`    | `java.util.List<T>`        | concrete type subject to finalisation    |

### §14.2.2 `Char` is a BMP scalar

Lyric `Char` is a BMP Unicode scalar value: one UTF-16 code unit that is not a surrogate half. It is a Java `char` on the JVM, and every way of producing one keeps that invariant — `s[i]` throws `StringIndexOutOfBoundsException` on a surrogate unit and `.toChar()` throws `ArithmeticException` on a surrogate or out-of-range value (both through small static helpers the compiler emits into the package class), and so does a `char` returned by an auto-FFI call or a static JDK field (`ArithmeticException` on a surrogate, via `__lyricFfiChar`). `Char` will widen to a full scalar value on every target (D221, #8225); this section describes the BMP rule in force until then. A supplementary-plane character is reached as a code point: `Std.String.codePointAt` / `codePoints` return `Int` scalar values, and `s.codeUnitAt(i)` is the raw `String.charAt` unit as an `Int`.

### §14.2.3 Records and opaque types

A Lyric `record Account { id: Long; balance: Long }` compiles to a Java record:

```java
public final record Account(long id, long balance) { … }
```

::: note
**Planned surface.** A `lyric.runtime.LyricRecord` marker interface and `@LyricOpaque` annotation for tooling (debugger, LSP) are planned but have not yet shipped. The class shapes above are correct; only the marker/annotation is deferred.
:::

An opaque type compiles to a final class with mangled private fields (names prefixed with `$`) and no public accessors. Construction is package-private; cross-module callers use the `pub` factory functions the Lyric source exposes.

### §14.2.4 Top-level functions

Top-level Lyric functions (not inside a record or interface) become `public static` methods on a generated class named `<package>$Funcs` (per `docs/18-jvm-emission.md` §11.1):

```lyric
// account.l
package Account

pub func deposit(acc: in Account, amount: in Long): Account { … }
```

```java
// Java caller
import lyric.account.Account;
import lyric.account.Account$Funcs;     // generated host class

Account updated = Account$Funcs.deposit(original, 100L);
```

## §14.3 Calling Lyric from Java

Adding a Lyric library to a Java project requires two things: the JAR on the module path, and a `requires` declaration in the Java module descriptor.

### §14.3.1 Maven / Gradle dependency

If the Lyric library is published to a Maven repository:

```xml
<!-- pom.xml -->
<dependency>
    <groupId>com.example</groupId>
    <artifactId>account</artifactId>
    <version>1.2.0</version>
</dependency>
```

```kotlin
// build.gradle.kts
dependencies {
    implementation("com.example:account:1.2.0")
}
```

For a locally built JAR, add it to the module path manually:

```sh
javac --module-path <lyric-runtime.jar>:<account.jar> …
```

### §14.3.2 JPMS module descriptor

For JPMS-modular Java projects, declare the dependency in `module-info.java`:

```java
module com.example.app {
    requires lyric.account;
    // Lyric.Std.Core is pulled in transitively via lyric.account's module-info
}
```

Non-modular projects (classpath-based) can use Lyric JARs as automatic modules without `module-info.java`.

### §14.3.3 Contracts at the boundary

Lyric contracts (`requires:` / `ensures:`) are enforced at runtime for `@runtime_checked` packages. A Java caller that violates a `requires:` clause will see a `lyric.runtime.ContractViolation` thrown (its exact JVM exception hierarchy is finalised in `docs/18-jvm-emission.md`). This is intentional: the contract is not just documentation, it is enforced.

For `@proof_required` packages, `lyric prove` proves the contracts statically. The build still compiles every clause into a runtime check, in every build profile, so a Java caller that violates a `requires:` clause sees the same `ContractViolation` as with a `@runtime_checked` package.

## §14.4 Testing on the JVM

`lyric test --target jvm` compiles a `@test_module` file using the JVM backend and produces a JAR containing stub methods annotated with `@lyric.runtime.jvm.LyricTest`:

```sh
lyric test --target jvm math_tests.l
```

Each `test "…" { … }` block becomes a `public static void __lyric_test_<i>()` method annotated with:

```java
@LyricTest(displayName = "addition works", sourceFile = "math_tests.l", sourceLine = 7)
```

The `@LyricTest` annotation carries `@Retention(RUNTIME)` and `@Target(METHOD)`, so it is visible to JVM tooling at runtime.

::: note
**Pending: full JUnit 5 engine.** `lyric test --target jvm` compiles the test JAR and annotates test methods with `@LyricTest` but does not yet invoke JUnit 5's `ConsoleLauncher` or the `LyricTestEngine`. A TAP-shaped runner handles `.NET`-target tests; the full JVM `TestEngine` that discovers `@LyricTest` methods and reports to the JUnit Platform is in progress. See `docs/32-junit-runner-sketch.md`.
:::

### §14.4.1 JUnit 5 integration (in progress)

Once the full `LyricTestEngine` ships, `lyric test --target jvm` will invoke the JUnit 5 `ConsoleLauncher` against the compiled test JAR:

```
Test run finished after 42 ms
[         3 tests found           ]
[         3 tests started         ]
[         3 tests successful      ]
[         0 tests failed          ]
```

You will also be able to run Lyric tests through any JUnit 5-compatible IDE or CI plugin (Maven Surefire, Gradle Test task, IntelliJ IDEA, Eclipse) by adding the Lyric test JAR to the test classpath. The `LyricTestEngine` registers itself via the `java.util.ServiceLoader` mechanism; no additional configuration is required.

### §14.4.2 What `@LyricTest` carries

| Annotation element | Type     | Content                              |
|--------------------|----------|--------------------------------------|
| `displayName`      | `String` | The test title from `test "…"`       |
| `sourceFile`       | `String` | Source file name, e.g. `math_tests.l`|
| `sourceLine`       | `int`    | Line number of the `test` declaration|

These are used by the `LyricTestEngine` for test display names and IDE navigation (jump-to-source), and are available to any custom JUnit 5 listener or reporter.

## §14.5 Maven dependencies in Lyric

Lyric JVM packages can depend on Maven Central libraries through the `[maven]` table in `lyric.toml`:

```toml
[maven]
"com.google.guava:guava" = "32.1.3-jre"
"org.apache.commons:commons-lang3" = "3.14.0"
```

Running `lyric restore` downloads the declared JARs to the local Maven cache (`~/.m2/repository/`) via `lyric-resolver.jar` and writes a classpath manifest at `target/restore/jvm-classpath.txt` (one JAR path per line). `lyric build --target jvm` reads that file and injects the JAR paths as `LYRIC_FFI_JARS` before invoking the self-hosted JVM emitter, so the auto-FFI resolver can find the Maven library's `.class` files and emit correct `invokevirtual`/`invokestatic` call sites. The build also copies `jvm-classpath.txt` to `bin/module-path.txt` so callers can pass it directly to `java --module-path`.

`[maven]` entries are a library's concern, not its consumers'. `lyric restore`
also reads the `[maven]` tables of every workspace and path dependency the
manifest reaches, directly or through other dependencies, and restores them
into the same `jvm-classpath.txt`. An application that depends on `lyric-web`
gets those Maven artifacts without declaring them. When two manifests name different
versions of the same artifact, the nearest one wins (the manifest itself,
then its direct dependencies, and so on) and `lyric restore` prints a note
naming the version it dropped.

A dependency compiled into a JVM build keeps its own `@cfg` features: its
`[features].default`, plus any `--features` you pass, normalized to the JVM
target. A library whose JVM kernel sits behind `@cfg(feature = "jvm")` is
compiled with that kernel even when the application declares no features.

To call into a Maven library, declare an `extern type` binding in your Lyric source:

```lyric
import Std.Core

extern type ImmutableList = "com.google.common.collect.ImmutableList"

pub func example(): Unit {
  val xs = ImmutableList.of("a", "b", "c")
  Console.println(xs.toString())
}
```

The `lyric-resolver.jar` tool resolves coordinates, handles transitive dependencies, and stores downloaded JARs in the local Maven cache. It must be available beside the `lyric` binary, or pointed to via `LYRIC_MAVEN_RESOLVER`. Both official distribution channels (the GitHub release archive and the `dotnet tool install lyric` NuGet package) bundle `lyric-resolver.jar` automatically, so a normal install needs no extra step. If it is not found (e.g. a from-source checkout that hasn't run `make maven-resolver`), `lyric restore` emits a note and succeeds (`.NET` builds are unaffected); a subsequent `lyric build --target jvm` will see no `LYRIC_FFI_JARS` and fail at type-resolution if Maven extern types are used.

`lyric-resolver.jar` itself is compiled for **Java 21** (class-file version 65.0), independent of the project's own `java_version`/`jvm_target` setting. Running `lyric restore` on a `lyric.toml` with a `[maven]` table therefore needs a Java 21+ JRE on `PATH` — CI images that still default to Java 17 fail with `UnsupportedClassVersionError` before any coordinate resolves.

**Which JDK.** The compiler reads the signatures of the JDK classes your `extern type` declarations name from the JDK itself: from its runtime image, `lib/modules`, which every JDK has, and from the `jmods/` directory only as a fallback. That is why `--target jvm` works on Temurin 25 and on any other JDK 24 or later built without `jmods/` (JEP 493), as well as on JDK 21 and 22; the supported range is JDK 21 and later. The compiler finds the JDK through `JAVA_HOME`, then the usual install directories. An image linked with `jlink --compress` is read when the compression is `zip`; the deprecated `compact-cp` is refused with a warning that names it.

For full details on the resolver protocol, version pinning, and the `[maven.options]` table, see `docs/31-maven-linking.md`.

## §14.6 Native binaries with GraalVM

A JAR still needs a JVM installed to run it. `lyric build --release --aot --target jvm`
removes that requirement: it builds the ordinary bundled JAR into
`.lyric-release/`, then compiles it ahead-of-time with GraalVM's `native-image`
into a standalone executable.

```sh
export GRAALVM_HOME=/path/to/graalvm-jdk-21
lyric build --release --aot --target jvm hello.l
./hello                     # no JVM on this machine required
```

The image entry point is the JAR manifest's `Main-Class`, which the emitter
already writes — there is no generated wrapper class. Restored `[maven]`
dependencies are passed as the image classpath, so a project with Maven deps
needs no extra flags. Project mode works the same way (`lyric build --release --aot
--target jvm` with no source file), with the entry package auto-detected from
whichever package declares `func main()`.

Three things are worth knowing:

- **The driver is found by convention.** `native-image` is probed at
  `$GRAALVM_HOME/bin`, then `$JAVA_HOME/bin`, then on `PATH`. When none has it
  the build fails listing every location it looked at.
- **`--no-fallback` is always passed.** Left to itself, `native-image` responds
  to a world it cannot close by silently emitting a *fallback image* — a
  launcher that still requires a JVM. That would mean the build exits 0
  having produced exactly the artifact you asked it to eliminate, so Lyric
  turns it into a build failure instead.
- **There is no cross-compilation.** `native-image` always builds for the
  machine running it. `--rid` may therefore only name the host platform;
  anything else is rejected before the build starts rather than producing a
  host binary under a cross-target name. Build on the target platform (or in a
  matching container).

`native-image` needs a C toolchain and zlib headers on the host
(`apt install build-essential zlib1g-dev` on Debian/Ubuntu,
`dnf install gcc glibc-devel zlib-devel` on Fedora, `xcode-select --install` on
macOS). Linux and macOS are supported; Windows is tracked in
[#1975](https://github.com/nichobbs/lyric-lang/issues/1975).

## Exercises

1. **Hello from the JVM**

   Write a `func main(): Unit` that prints `"Hello from Lyric on the JVM!"`. Compile it with `lyric build --target jvm` and run it with `java -jar`. Confirm the output.

2. **Record round-trip**

   Define a `record Point { x: Int; y: Int }` and a `pub func` that returns one. Write a Java `main` method that imports the Lyric JAR, calls the function, and prints the point's `x` and `y` fields using the Java record accessor methods. Confirm that the Java record's `toString` produces a human-readable representation.

3. **JVM test run**

   Write a `@test_module` file with two `test` blocks: one that passes and one that deliberately fails with `assertTrue(false, "expected failure")`. Run `lyric test --target jvm` and observe the output. Inspect the generated JAR with `jar -tf` to see the `@LyricTest`-annotated class.

4. **Type mapping exploration**

   Write a Lyric function that accepts `Int`, `Long`, `String`, and `Bool` parameters and returns a `record` containing all four. Compile to JVM and open the resulting class file with `javap -p -s` to see the exact Java descriptor the emitter chose for each parameter type. Compare the result to the type mapping table in §14.2.1.

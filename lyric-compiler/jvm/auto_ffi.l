//! jvm/auto_ffi.l — JDK metadata-based auto-FFI resolution for the JVM backend.
//!
//! Resolves `extern type Math = "java.lang.Math"` call sites at compile time by
//! reading the actual method signatures from the JDK's own class files: the
//! runtime image `lib/modules` (`Jvm.Jimage`), which every JDK has, and the
//! `.jmod` files where the JDK ships them (JDK 24 and later may not, JEP 493).  The resolved signature drives correct `invokestatic` / `invokevirtual`
//! emission instead of the legacy `([Object...])Object` guess.
//!
//! JDK discovery: JAVA_HOME → /usr/lib/jvm/* → /Library/Java/JavaVirtualMachines/*
//! → C:/Program Files/Java/*.  The first directory containing `lib/modules`
//! (the image) or `jmods/java.base.jmod` (the jmods) wins, each searched for on
//! its own.
//!
//! Class loading: classes are loaded lazily on first request and cached.  The
//! runtime image is tried first; the image is read once per process and shared
//! by every context.  Where the image is missing or cannot be decoded, the jmods
//! follow: java.base.jmod first (the vast majority of JDK classes), then the
//! other JMODs in listing order.
//!
//! Overload resolution: argument types from the Lyric call site (expressed as
//! JVM descriptor strings: "I", "J", "D", "F", "Z", "Ljava/lang/String;", etc.)
//! are scored against each candidate overload.  Widening numeric conversions are
//! accepted at a lower score than exact matches.
package Jvm.AutoFfi

import Std.Core
import Std.Collections
import Std.Environment as Env
import Std.File as File
import Std.String as Str
import Std.Zip as Zip
import Std.Encoding
import Std.Console as Console
import Jvm.ClassReader
import Jvm.Jimage

// ── Auto-FFI context ──────────────────────────────────────────────────────────
pub record AutoFfiCtx {
  // The JDK home whose `lib/modules` runtime image holds the platform classes,
  // or "" when none was found (the jmods, if any, are then the only source).
  jdkHome: String
  jmodsDir: String
  // Colon-separated list of additional JAR paths for Maven/non-JDK classes.
  // Populated from the LYRIC_FFI_JARS environment variable at context creation.
  jarPaths: List[String]
  // Resolved-class cache as two parallel lists (binaryName → ClassInfo) rather
  // than a `Map`: the stage-0 bootstrap emitter miscompiles `Map`/`Option`
  // value threading for cross-package record element types (e.g.
  // `Map[String, ClassInfo]` lookups silently drop the hit), so the loading
  // chain uses plain `List` accumulators it compiles correctly.
  cacheKeys: List[String]
  cacheVals: List[ClassInfo]
  // Negative-lookup cache: binary names (e.g. "Pkg/MyRecord") that were not
  // found in any JMOD or JAR.  Prevents repeated JMOD central-directory scans
  // for Lyric-native record types whose JVM binary name will never match a
  // class entry (#2181).  Same parallel-list pattern, keyed by binary name.
  missKeys: List[String]
  // ── JDK discovery ─────────────────────────────────────────────────────────────
}

func probeJmodsDir(dir: in String, found: in List[String]): Unit {
  if found.count == 0 and File.fileExists(dir + "/java.base.jmod") {
    found.add(dir)
  }
}

func findJmodsDir(): String {
  val found: List[String] = newList()

  val javaHome = Env.getVarOrDefault("JAVA_HOME", "")
  if javaHome.length > 0 {
    probeJmodsDir(javaHome + "/jmods", found)
  }

  // Linux: /usr/lib/jvm/<jdk-dir>/jmods
  if found.count == 0 {
    match File.listDirs("/usr/lib/jvm") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJmodsDir(dirs[i] + "/jmods", found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  // macOS: /Library/Java/JavaVirtualMachines/<dir>/Contents/Home/jmods
  if found.count == 0 {
    match File.listDirs("/Library/Java/JavaVirtualMachines") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJmodsDir(dirs[i] + "/Contents/Home/jmods", found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  // Windows: C:/Program Files/Java/<dir>/jmods
  if found.count == 0 {
    match File.listDirs("C:/Program Files/Java") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJmodsDir(dirs[i] + "/jmods", found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  if found.count > 0 {
    found[0]
  } else {
    ""
  }
}

// True when `dir` holds a JDK runtime image.
func hasRuntimeImage(dir: in String): Bool {
  File.fileExists(dir + "/lib/modules")
}

func probeJdkHome(dir: in String, found: in List[String]): Unit {
  if found.count == 0 and hasRuntimeImage(dir) {
    found.add(dir)
  }
}

// The JDK home whose `lib/modules` auto-FFI reads: JAVA_HOME, else the home of
// the JDK the jmods were found in, else the JDKs the platform installs under
// its usual directories.
func findJdkHome(jmodsDir: in String): String {
  val found: List[String] = newList()

  val javaHome = Env.getVarOrDefault("JAVA_HOME", "")
  if javaHome.length > 0 {
    probeJdkHome(javaHome, found)
  }

  if found.count == 0 and jmodsDir.length > 0 and jmodsDir.endsWith("/jmods") {
    probeJdkHome(jmodsDir.substring(0, jmodsDir.length - 6), found)
  }

  if found.count == 0 {
    match File.listDirs("/usr/lib/jvm") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJdkHome(dirs[i], found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  if found.count == 0 {
    match File.listDirs("/Library/Java/JavaVirtualMachines") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJdkHome(dirs[i] + "/Contents/Home", found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  if found.count == 0 {
    match File.listDirs("C:/Program Files/Java") {
      case Ok(dirs) -> {
        var i = 0
        while i < dirs.count and found.count == 0 {
          probeJdkHome(dirs[i], found)
          i = i + 1
        }
      }
      case Err(_) -> ()
    }
  }

  if found.count > 0 {
    found[0]
  } else {
    ""
  }
}

// True when the running Lyric CLI process's own host platform is Windows.
// Mirrors the `Str.startsWith(rid, "win")` check against
// `Std.Environment.runtimeIdentifier()` (e.g. "win-x64", "linux-x64",
// "osx-arm64") already used in `app_host.l` / `release.l`.  This is the host
// platform the CLI itself runs on — `LYRIC_FFI_JARS` is set by the shell
// that invokes the CLI, so its separator convention follows that host, not
// the JVM target being compiled for.
func isWindowsHost(): Bool {
  Str.startsWith(Env.runtimeIdentifier(), "win")
}

// Split a path-list string into individual paths on a single caller-chosen
// separator character, using the platform-correct separator only: `;` on
// Windows, `:` everywhere else (#2214).  Splitting on BOTH characters
// unconditionally (the previous behaviour) misparsed a Windows absolute
// path's drive-letter colon (e.g. `C:\foo.jar;D:\bar.jar` split into four
// bogus parts instead of two).
//
// Takes `isWin` explicitly (rather than calling `isWindowsHost()` directly)
// so tests can exercise the Windows-separator behaviour deterministically
// regardless of the actual host the test suite runs on — the same
// explicit-platform-parameter pattern `AppHost.launcherName` /
// `AppHost.preferHostRid` use for testability.
pub func splitPathListOn(s: in String, isWin: in Bool): List[String] {
  val sep = if isWin { ';' } else { ':' }
  val parts: List[String] = newList()
  var start = 0
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    if c == sep {
      if i > start {
        parts.add(s.substring(start, i - start))
      }
      start = i + 1
    }
    i = i + 1
  }
  if s.length > start {
    parts.add(s.substring(start, s.length - start))
  }
  parts
}

func splitPathList(s: in String): List[String] {
  splitPathListOn(s, isWindowsHost())
}

// Discover additional JAR paths from the LYRIC_FFI_JARS environment variable.
// LYRIC_FFI_JARS is a colon-separated (Unix) or semicolon-separated (Windows)
// list of absolute paths to JAR files to include in auto-FFI class resolution.
// Set it to the classpath of resolved Maven dependencies, e.g.:
//   export LYRIC_FFI_JARS=$(mvn -q dependency:build-classpath \
//     -DincludeTypes=jar -Dmdep.outputFile=/dev/stdout 2>/dev/null)
func findJarPaths(): List[String] {
  val raw = Env.getVarOrDefault("LYRIC_FFI_JARS", "")
  if raw.length == 0 {
    return newList()
  }
  val paths = splitPathList(raw)
  for p in paths {
    checkFfiJarReadable(p)
  }
  paths
}

// A `LYRIC_FFI_JARS` entry that is not a readable jar is `J016` naming the path, reported when the list is read and before any lowering:
// left alone, the class it should have supplied is not found and the build ends in an internal-error message about an extern call (#10080).
func checkFfiJarReadable(path: in String): Unit {
  if not File.fileExists(path) {
    panic("error[J016]: LYRIC_FFI_JARS names '" + path + "', which does not exist or is not a file")
  }
  match File.readBytes(path) {
    case Ok(bytes) -> match Zip.readPrefixedZipDirectory(bytes, archiveZipLimits()) {
      case Ok(_) -> ()
      case Err(_) -> panic(
        "error[J016]: LYRIC_FFI_JARS names '" + path + "', which is not a readable jar"
      )
    }
    case Err(_) -> panic("error[J016]: LYRIC_FFI_JARS names '" + path + "', which cannot be read")
  }
}

/// Build the auto-FFI context.  Discovers the JDK runtime image and the jmods
/// directory via $JAVA_HOME and common system paths, and reads additional JAR paths from
/// the LYRIC_FFI_JARS environment variable.  The class cache starts empty.
pub func buildAutoFfiCtx(): AutoFfiCtx {
  val jmodsDir = findJmodsDir()
  AutoFfiCtx(
    jdkHome = findJdkHome(jmodsDir),
    jmodsDir = jmodsDir,
    jarPaths = findJarPaths(),
    cacheKeys = newList(),
    cacheVals = newList(),
    missKeys = newList()
  )
}

// ── Class loading ─────────────────────────────────────────────────────────────
//
// The whole chain reads each JMOD directly (no byte / entry caches) and
// threads results through plain `var` accumulators rather than returning
// `Option`/`Map` values out of `match`-arm or `try`-expression positions.
// This is deliberate: the stage-0 bootstrap emitter that compiles this
// self-hosted compiler package miscompiles those patterns for cross-package
// record types (it drops the value, yielding a spurious `None`), so the
// loading chain sticks to assign-into-`var` control flow it lowers correctly.
// Convert "java.lang.Math" → "classes/java/lang/Math.class"  (JMOD layout)
func javaFqnToJmodEntry(javaFqn: in String): String {
  "classes/" + javaFqn.replace(".", "/") + ".class"
}

// Convert "java.lang.Math" → "java/lang/Math.class"  (JAR layout — no classes/ prefix)
func javaFqnToJarEntry(javaFqn: in String): String {
  javaFqn.replace(".", "/") + ".class"
}

// True when `opt` carries a value.  Used in place of an `Option`-returning
// `match` arm so the stage-0 emitter keeps the wrapped record intact.
func classFound(opt: in Option[ClassInfo]): Bool {
  var found = false
  match opt {
    case Some(_) -> {
      found = true
    }
    case None -> ()
  }
  found
}

// `Std.Zip`'s default bounds, but as many entries as a zip without ZIP64 can
// hold: `java.base.jmod` alone has over 7,000, and a large JAR more than
// `Std.Zip`'s default 10,000.
func archiveZipLimits(): Zip.ZipLimits {
  Zip.ZipLimits(maxEntries = 65535, maxEntrySize = 536870912i64, maxTotalSize = 4294967296i64, maxRatio = 1000i64)
}

// Try to load and parse a class entry from a specific JMOD or JAR archive.
// Returns the parsed `ClassInfo` or `None` when the entry is absent or
// the archive is unreadable or malformed.  `readPrefixedZipDirectory` reads
// both JMODs (a zip after a 4-byte "JM" header, entries written with
// streaming data descriptors) and plain JARs.
func tryLoadFromArchive(archivePath: in String, entryPath: in String): Option[ClassInfo] {
  var result: Option[ClassInfo] = None
  if File.fileExists(archivePath) {
    match File.readBytes(archivePath) {
      case Ok(bytes) -> match Zip.readPrefixedZipDirectory(bytes, archiveZipLimits()) {
        case Ok(entries) -> {
          for e in entries {
            if e.name == entryPath {
              match Zip.readZipEntry(bytes, e) {
                case Ok(classBytes) -> {
                  result = parseClass(classBytes)
                }
                case Err(_) -> ()
              }
              break
            }
          }
        }
        case Err(_) -> ()
      }
      case Err(_) -> ()
    }
  }
  result
}

// The runtime images read so far, by path, shared by every context of the
// process: a compilation builds several contexts, and an image is over a
// hundred megabytes.  An image that cannot be used is kept as an empty slice so
// it is not read again.
val jimagePaths: List[String] = newList()

val jimageBytes: List[slice[Byte]] = newList()

// The images already reported to the user as unusable.
val jimageWarned: List[String] = newList()

func warnJimageOnce(path: in String, why: in String): Unit {
  if not jimageWarned.contains(path) {
    jimageWarned.add(path)
    Console.error("warning: JDK auto-FFI cannot use " + path + ": " + why)
  }
}

func runtimeImage(path: in String): slice[Byte] {
  var i = 0
  while i < jimagePaths.count {
    if jimagePaths[i] == path {
      return jimageBytes[i]
    }
    i = i + 1
  }
  var image: slice[Byte] = encodeUtf8("")
  match File.readBytes(path) {
    case Ok(bytes) -> {
      if isJimage(bytes) {
        image = bytes
      } else {
        warnJimageOnce(path, "it is not a jimage")
      }
    }
    case Err(_) -> warnJimageOnce(path, "it could not be read")
  }
  jimagePaths.add(path)
  jimageBytes.add(image)
  image
}

// Load and parse a JDK class from the runtime image of `jdkHome`.  A class that
// is not in the image is `None`; an image whose resources cannot be decoded is
// reported once.
func tryLoadFromJimage(jdkHome: in String, javaFqn: in String): Option[ClassInfo] {
  var result: Option[ClassInfo] = None
  val path = jdkHome + "/lib/modules"
  val image = runtimeImage(path)
  if image.length > 0 {
    match readJimageClass(image, javaFqn.replace(".", "/")) {
      case Ok(classBytes) -> {
        result = parseClass(classBytes)
      }
      case Err(why) -> {
        if Str.contains(why, "compress") or Str.contains(why, "damaged") or Str.contains(why, "inflate") {
          warnJimageOnce(path, why)
        }
      }
    }
  }
  result
}

// Convenience wrapper: try to load a class from a JMOD using the JMOD entry
// path convention ("classes/...").
func tryLoadFromJmod(jmodPath: in String, entryPath: in String): Option[ClassInfo] {
  tryLoadFromArchive(jmodPath, entryPath)
}

func loadClassInfo(ctx: in AutoFfiCtx, javaFqn: in String): Option[ClassInfo] {
  val jmodEntryPath = javaFqnToJmodEntry(javaFqn)
  val jarEntryPath = javaFqnToJarEntry(javaFqn)

  // -- JDK runtime image (lib/modules) --
  var result: Option[ClassInfo] = None
  if ctx.jdkHome.length > 0 {
    result = tryLoadFromJimage(ctx.jdkHome, javaFqn)
  }

  // -- JDK jmods, where the JDK ships them --
  if not classFound(result) and ctx.jmodsDir.length > 0 {
    val baseJmod = ctx.jmodsDir + "/java.base.jmod"
    // java.base.jmod holds the vast majority of JDK classes; try it first.
    result = tryLoadFromJmod(baseJmod, jmodEntryPath)

    // Otherwise scan the remaining JMODs in listing order.
    if not classFound(result) {
      match File.listFiles(ctx.jmodsDir) {
        case Ok(jmodFiles) -> {
          var ji = 0
          while ji < jmodFiles.count and not classFound(result) {
            val jmod = jmodFiles[ji]
            if jmod != baseJmod and jmod.endsWith(".jmod") {
              result = tryLoadFromJmod(jmod, jmodEntryPath)
            }
            ji = ji + 1
          }
        }
        case Err(_) -> ()
      }
    }
  }

  // ── Maven / additional JARs (LYRIC_FFI_JARS) ──────────────────────────────
  // Scan each JAR path if the class was not found in the JDK jmods.  JAR
  // entries use the flat "com/example/Foo.class" path (no "classes/" prefix).
  if not classFound(result) {
    var ji = 0
    while ji < ctx.jarPaths.count and not classFound(result) {
      result = tryLoadFromArchive(ctx.jarPaths[ji], jarEntryPath)
      ji = ji + 1
    }
  }

  result
}

// Adds a freshly loaded ClassInfo to the parallel-list cache.  Called with
// `ci` as a direct function-argument from the loadClass match arm — the
// known-safe pattern under stage-0, which drops cross-package record bindings
// when they are accessed inside a block body (`case Some(ci) -> { ci.field }`).
func addClassToCache(ctx: in AutoFfiCtx, binaryName: in String, ci: in ClassInfo): Unit {
  ctx.cacheKeys.add(binaryName)
  ctx.cacheVals.add(ci)
}

/// Load (and cache) the public-method surface for a Java class.
/// `javaFqn` is the dotted name e.g. "java.lang.Math".
/// Negative lookups are cached in `ctx.missKeys` so that Lyric-native record
/// types (whose JVM binary names never match a JMOD entry) don't trigger a
/// repeated JMOD central-directory scan on every method call (#2181).
pub func loadClass(ctx: in AutoFfiCtx, javaFqn: in String): Option[ClassInfo] {
  val binaryName = javaFqn.replace(".", "/")

  // Linear scan of the positive cache (see `AutoFfiCtx`).
  var i = 0
  while i < ctx.cacheKeys.count {
    if ctx.cacheKeys[i] == binaryName {
      return Some(value = ctx.cacheVals[i])
    }
    i = i + 1
  }

  // Linear scan of the negative (miss) cache: skip the JMOD scan entirely for
  // binary names already known to be absent.
  var mi = 0
  while mi < ctx.missKeys.count {
    if ctx.missKeys[mi] == binaryName {
      return None
    }
    mi = mi + 1
  }

  var currentFqn = javaFqn
  var loaded: Option[ClassInfo] = None
  var done = false

  while not done {
    loaded = loadClassInfo(ctx, currentFqn)
    match loaded {
      case Some(_) -> {
        done = true
      }
      case None -> {
        // Try replacing the last dot with '$'
        var lastDotIdx = -1
        var idx = 0
        while idx < currentFqn.length {
          if currentFqn.substring(idx, 1) == "." {
            lastDotIdx = idx
          }
          idx = idx + 1
        }
        if lastDotIdx >= 0 {
          currentFqn = currentFqn.substring(0, lastDotIdx) + "$" +
            currentFqn.substring(lastDotIdx + 1, currentFqn.length - lastDotIdx - 1)
        } else {
          done = true
        }
      }
    }
  }

  // Pass `ci` as a direct function argument from the match arm expression
  // (not inside a block body) so stage-0 lowers the binding correctly.
  match loaded {
    case Some(ci) -> addClassToCache(ctx, binaryName, ci)
    case None -> ctx.missKeys.add(binaryName)
  }
  loaded
}

// ── Overload resolution ───────────────────────────────────────────────────────
// Parse parameter descriptor list from a JVM method descriptor "(params)ret".
// Each element is a raw descriptor string: "I", "J", "Ljava/lang/String;", etc.
pub func parseDescriptorParams(descriptor: in String): List[String] {
  val params: List[String] = newList()
  val len = descriptor.length
  if len < 2 or Str.charAtOrReplacement(descriptor, 0) != '(' {
    return params
  }
  var i = 1
  while i < len and Str.charAtOrReplacement(descriptor, i) != ')' {
    val ch = Str.charAtOrReplacement(descriptor, i)
    if ch == 'L' {
      var j = i + 1
      while j < len and Str.charAtOrReplacement(descriptor, j) != ';' {
        j = j + 1
      }
      // Include the full "L...;" form: start=i, count=j-i+1
      params.add(descriptor.substring(i, j - i + 1))
      i = j + 1
    } else if ch == '[' {
      // Array: capture every leading bracket (multi-dimensional arrays, e.g.
      // "[[I" for int[][] or "[[Ljava/lang/String;" for String[][][], carry
      // MULTIPLE leading '[' before the element-type character — JVMS §4.3.2's
      // FieldType grammar allows unbounded array-dimension nesting) plus the
      // element type.
      val start = i
      while i < len and Str.charAtOrReplacement(descriptor, i) == '[' {
        i = i + 1
      }
      if i < len and Str.charAtOrReplacement(descriptor, i) == 'L' {
        while i < len and Str.charAtOrReplacement(descriptor, i) != ';' {
          i = i + 1
        }
        i = i + 1
      } else {
        i = i + 1
      }
      params.add(descriptor.substring(start, i - start))
    } else {
      params.add("" + ch)
      i = i + 1
    }
  }
  params
}

// True when `desc` is one of the 8 JVM primitive array descriptors
// (`boolean[]`/`char[]`/`float[]`/`double[]`/`byte[]`/`short[]`/`int[]`/
// `long[]`).  Self-contained (no dependency on `Jvm.Codegen`'s `JvmType`) so
// `scoreParamMatch` can recognize any primitive array as a valid — if
// low-priority — target for a Lyric slice argument.
func isPrimitiveArrayDesc(desc: in String): Bool {
  desc == "[Z" or desc == "[C" or desc == "[F" or desc == "[D" or desc == "[B" or desc == "[S" or desc == "[I" or
    desc == "[J"
}

// Context-free descriptor scoring (numeric widening, exact match, any-ref→Object,
// slice→primitive-array).  Returns -1 for incompatible AND for reference/reference
// pairs — those need the class hierarchy, which `scoreParam` resolves via
// `isAssignableRef`.  Module-private: external callers must use `scoreParam` (which
// layers the IS-A check on top), so a bare reference/reference pair here never
// means "definitively incompatible".
//
// `argIsNarrowedSliceErasure` (#6745): true only when `argDesc` is a
// SCORE-ONLY primitive-array descriptor that `ffiScoreDescFor` synthesized by
// narrowing a `slice[T]` argument whose REAL runtime representation is
// `[Ljava/lang/Object;` — never true for a genuinely primitive-array-typed
// argument (e.g. a JDK method's real `char[]`/`int[]` return value flowing
// straight into another call).  Gates the reverse-compatibility arm below:
// see that arm's comment for why the distinction matters.
func scoreParamMatch(argDesc: in String, paramDesc: in String, argIsNarrowedSliceErasure: in Bool): Int {
  if argDesc == paramDesc {
    return 10
  }
  // exact match
  // Primitive → java/lang/Object: valid via boxing (`emitFfiCoerce` boxes),
  // low priority so an exact-primitive overload always wins.  Lets JDK
  // collection methods take raw primitives (`ArrayList.add(7)`,
  // `bytes.add(0xFF)` on a List[Byte]).
  if paramDesc == "Ljava/lang/Object;" {
    if argDesc == "I" or argDesc == "J" or argDesc == "D" or argDesc == "F" or argDesc == "Z" or argDesc == "B" or argDesc == "C" or argDesc == "S" {
      return 2
    }
  }
  // Numeric widening
  if argDesc == "I" {
    if paramDesc == "J" {
      return 7
    }
    if paramDesc == "D" {
      return 5
    }
    if paramDesc == "F" {
      return 5
    }
    return -1
  }
  if argDesc == "J" {
    if paramDesc == "D" {
      return 5
    }
    if paramDesc == "F" {
      return 3
    }
    return -1
  }
  if argDesc == "F" {
    if paramDesc == "D" {
      return 5
    }
    return -1
  }
  // byte/short/char widening (#6769, JLS §5.1.2): the JVM represents all four
  // integral-below-int types (`byte`/`short`/`char`/`int`) on the same `int`
  // operand-stack slot, so — unlike int→long/float/double above — no
  // conversion bytecode is emitted for a byte/short/char argument reaching an
  // `int` parameter; `emitFfiCoerce` already treats that case as a no-op.
  // `char` widens directly to int/long/float/double (never to `short`, and
  // never FROM `byte`/`short` — JLS's byte/short/char are mutually
  // non-widening siblings). Scores decrease with each additional widening
  // step, mirroring the int-widening arms above.
  if argDesc == "B" {
    if paramDesc == "S" {
      return 8
    }
    if paramDesc == "I" {
      return 7
    }
    if paramDesc == "J" {
      return 6
    }
    if paramDesc == "F" {
      return 5
    }
    if paramDesc == "D" {
      return 4
    }
    return -1
  }
  if argDesc == "S" {
    if paramDesc == "I" {
      return 7
    }
    if paramDesc == "J" {
      return 6
    }
    if paramDesc == "F" {
      return 5
    }
    if paramDesc == "D" {
      return 4
    }
    return -1
  }
  if argDesc == "C" {
    if paramDesc == "I" {
      return 7
    }
    if paramDesc == "J" {
      return 6
    }
    if paramDesc == "F" {
      return 5
    }
    if paramDesc == "D" {
      return 4
    }
    return -1
  }
  // Any reference type → java/lang/Object.  Also a REFERENCE-ELEMENT array
  // (`[L...;`) — arrays are objects in the JVM type system too (JLS §10.7),
  // so `Objects.isNull(File[])` or any other genuine JDK API's
  // `Object`-typed parameter accepts a reference-array argument exactly
  // like it accepts a plain reference (#4775: previously only a LYRIC
  // slice's `[Ljava/lang/Object;` had an array rule at all, and only for
  // widening to a PRIMITIVE array param — a real, non-slice Java array
  // return value like `java.io.File.listFiles()`'s `File[]` had no rule
  // matching it to `Object` at all, so `Objects.isNull(children)` failed
  // overload resolution outright). Deliberately NOT extended to a
  // primitive-element array descriptor (`[C`/`[B`/etc.) — those interact
  // with `slice[T]`'s own primitive-array codegen/element-type inference
  // in ways this narrow fix doesn't need to touch, and widening them here
  // regressed `slice_array_abi_self_test.l`; a genuine primitive array
  // reaches `Object` only through the lowest-priority arm further down.
  if paramDesc == "Ljava/lang/Object;" and (argDesc.startsWith("L") or argDesc.startsWith("[L")) {
    return 3
  }
  if argDesc == "" and paramDesc.startsWith("L") {
    return 3
  }
  // Lyric slice (`[Ljava/lang/Object;`, the erased slice[T] representation)
  // → any JDK primitive array.  `emitFfiCoerce` materialises a real
  // primitive array by unboxing each element (generalized from a
  // byte[]-only special case), so this is a valid (if low-priority) match
  // for any of the 8 JVM primitive array element types.  Enables
  // `_kernel_jvm` hosts to hand slices to JDK APIs such as
  // `java.security.MessageDigest.digest(byte[])` or `String(char[])`.
  if argDesc == "[Ljava/lang/Object;" and isPrimitiveArrayDesc(paramDesc) {
    return 2
  }
  // Reverse-compatibility (#6696): `ffiScoreDescFor` narrows a `slice[T]`
  // argument's SCORE-ONLY descriptor (never its actual runtime
  // representation — see that function's header comment) to a primitive
  // array shape when `T` is a JVM primitive, so a competing primitive-array
  // overload (`int[] Arrays.copyOf(int[], int)`) outscores a same-named
  // generic-array overload erased to `Object[]` (#6662/#5526). But some JDK
  // methods declare `Object[]` — including a `T...` varargs parameter's
  // erasure — as their ONLY sensible target (`Arrays.asList`, `Objects.hash`,
  // `String.format`), and a Lyric slice's actual runtime representation is
  // ALWAYS `Object[]` (boxed elements) regardless of its declared element
  // type, so the narrowed primitive-array descriptor is still a genuinely
  // valid — if low-priority — match against an `Object[]` parameter. This is
  // a REFINEMENT, not a replacement: when a real primitive-array overload
  // also exists for the same name, its exact match (10) still outscores this
  // fallback (2), so `Arrays.copyOf`-shaped disambiguation is unaffected;
  // this rule only becomes load-bearing when `Object[]` is the only
  // candidate, where without it NO overload would score >= 0 and the call
  // would panic at compile time instead of resolving.
  //
  // GATED on `argIsNarrowedSliceErasure` (#6745): a genuinely
  // primitive-array-typed argument (real JDK metadata, e.g. a `char[]`
  // returned by `Character.toChars` and passed straight into another call)
  // is indistinguishable from a narrowed `slice[T]` descriptor by shape
  // alone — both are e.g. `"[I"` — but its REAL runtime representation IS
  // `"[I"`, not `[Ljava/lang/Object;`. `emitFfiCoerce` has no rule to box a
  // real primitive array element-by-element into a fresh `Object[]` (only
  // the reverse: unboxing an already-`Object[]`-erased slice into a
  // primitive array), so accepting this match for a genuine primitive array
  // emits no coercion at all — the real `int[]`/`char[]`/… reference is
  // left on the stack where an `Object[]` is expected, which the JVM
  // verifier correctly rejects at class load. Only a caller that already
  // knows the argument's TRUE runtime shape is `[Ljava/lang/Object;` (i.e.
  // `ffiScoreDescFor` narrowed it for scoring purposes only) may set this
  // flag; every other caller must pass `false`, which correctly fails this
  // arm and lets the call fall through to a compile-time
  // "no matching overload" diagnostic instead of silently miscompiling.
  if argIsNarrowedSliceErasure and isPrimitiveArrayDesc(argDesc) and paramDesc == "[Ljava/lang/Object;" {
    return 2
  }
  // Same reverse-compatibility narrowing as the arm above, but for a bare
  // `Object` parameter rather than `Object[]` (#6546): `List[slice[Int]].
  // add(row)` narrows `row`'s score descriptor to `[I` (via
  // `ffiScoreDescFor`/`indexedElemTypeOverride` resolving the argument's
  // declared `slice[Int]` element type), and the only real overload is
  // `java.util.ArrayList.add(Ljava/lang/Object;)Z` — a SINGLE boxed `Object`
  // parameter, not an array parameter of any shape. The line-551 arm above
  // already accepts the real (un-narrowed) `[Ljava/lang/Object;` erasure
  // against a bare `Object` parameter (any array IS-A `Object`, JLS §10.7);
  // this is the identical fact, reached through the narrowed descriptor
  // instead — a Lyric `slice[T]`'s REAL runtime representation is always
  // `Object[]`, which is `Object`-assignable regardless of which primitive
  // element type `ffiScoreDescFor` narrowed it to for scoring. Gated on
  // `argIsNarrowedSliceErasure` for the identical reason as the arm above: a
  // genuinely primitive-array-typed argument's real runtime class is the
  // primitive array itself, not `Object[]` — `emitFfiCoerce`'s
  // "primitive → Object" arm treats any `JArray` as needing no coercion
  // either way, so this scoring rule is what decides whether the call
  // resolves at all, not how the value is later moved.
  if argIsNarrowedSliceErasure and isPrimitiveArrayDesc(argDesc) and paramDesc == "Ljava/lang/Object;" {
    return 3
  }
  // A genuine primitive array (a numeric `array[N, T]` is `int[]`/`float[]`/...
  // on this target, #8041) is an `Object` too, so it is accepted by an
  // `Object` parameter (`ArrayList.add` of a `List[array[3, Int]]`). Scored
  // below every other match so an overload taking the array type itself, or
  // a narrowed slice's arm above, always wins.
  if isPrimitiveArrayDesc(argDesc) and paramDesc == "Ljava/lang/Object;" {
    return 1
  }
  // Reference/reference pairs are not classified here: the descriptor strings
  // alone do not carry the class hierarchy.  `scoreParam` (which has the auto-FFI
  // context) resolves these via `isAssignableRef`, scoring a verified IS-A match
  // above the blind fallback.  Returning -1 keeps this function pure.
  return -1
}

// `Lxxx;` reference descriptor → JVM binary name (`Ljava/util/List;` ->
// `java/util/List`); "" for any non-object descriptor (primitive, array, …).
pub func refDescToBinary(desc: in String): String {
  if desc.length >= 3 and desc.startsWith("L") and desc.endsWith(";") {
    desc.substring(1, desc.length - 2)
  } else {
    ""
  }
}

// True when reference type `fromBin` IS-A `toBin` per loaded class metadata:
// a breadth-first walk of `fromBin`'s whole supertype graph, following each
// visited class's superclass AND every directly-declared interface, so an
// interface reached through a super-interface (`java/util/List` ->
// `SequencedCollection` -> `Collection` -> `Iterable`) is found the same way
// the MSIL scorer's base-chain walk finds an `Extends` upcast.  A type whose
// class file cannot be loaded ends that branch of the walk; an unprovable
// assignability returns `false` and the caller falls back to the permissive
// blind match — never a rejection.  Uses the load -> `findCacheIdx` ->
// `cacheVals[idx]` walk to dodge the stage-0 Option binding bug.
func isAssignableRef(ctx: in AutoFfiCtx, fromBin: in String, toBin: in String): Bool {
  if fromBin == toBin {
    return true
  }
  if toBin == "java/lang/Object" {
    return true
  }
  val queue: List[String] = newList()
  val seen: List[String] = newList()
  queue.add(fromBin)
  var qi = 0
  // Bounds the walk on a malformed or cyclic hierarchy.
  while qi < queue.count and qi < 256 {
    val cur = queue[qi]
    qi = qi + 1
    if cur == toBin {
      return true
    }
    if cur.length > 0 and not binNameSeen(seen, cur) {
      seen.add(cur)
      loadClass(ctx, cur.replace("/", "."))
      val idx = findCacheIdx(ctx, cur)
      if idx >= 0 {
        val ci = ctx.cacheVals[idx]
        var i = 0
        while i < ci.interfaces.count {
          queue.add(ci.interfaces[i])
          i = i + 1
        }
        if ci.superName.length > 0 {
          queue.add(ci.superName)
        }
      }
    }
  }
  false
}

// True when `desc` is the reference descriptor of the shared, bundle-wide
// closure functional interface (`LLyric/Lyric$Lambda;` — see
// `Jvm.Codegen.lambdaIfaceName`; unified to one binary name across every
// package by #5388/#5251, previously `L<pkg>/Lyric$Lambda;` per package).
// `$` is not a Lyric identifier character, so no user-declared type can
// produce this suffix; matching on the suffix (rather than the exact fixed
// name) keeps this check resilient to that naming history.
func isLyricLambdaDesc(desc: in String): Bool {
  desc.startsWith("L") and desc.endsWith("/Lyric$Lambda;")
}

// True when `m` has the same signature as a public method of java.lang.Object
// (JLS §9.8: such abstract redeclarations — e.g. `Comparator.equals(Object)` —
// do not count against an interface's single-abstract-method requirement).
// Object's other public methods (`getClass`, `notify`, `notifyAll`, `wait`)
// are final and can never be redeclared abstract, so three checks suffice.
func isObjectSigMethod(m: in ClassMethod): Bool {
  (m.name == "equals" and m.descriptor == "(Ljava/lang/Object;)Z") or (m.name == "hashCode" and m.descriptor == "()I") or
    (m.name == "toString" and m.descriptor == "()Ljava/lang/String;")
}

// Accumulate the distinct abstract instance methods (name + descriptor,
// Object-signature redeclarations excluded) of interface `bin` and its
// transitive superinterfaces into `acc`/`accKeys`.  Uses the
// load → `findCacheIdx` → `cacheVals[idx]` walk (see `isAssignableRef`).
func collectAbstractIfaceMethods(
  ctx: in AutoFfiCtx,
  bin: in String,
  acc: in List[ClassMethod],
  accKeys: in List[String],
  visited: in List[String],
): Unit {
  if visited.contains(bin) {
    return ()
  }
  visited.add(bin)
  loadClass(ctx, bin.replace("/", "."))
  val idx = findCacheIdx(ctx, bin)
  if idx < 0 {
    return ()
  }
  val ci = ctx.cacheVals[idx]
  if not ci.isInterface {
    return ()
  }
  var i = 0
  while i < ci.methods.count {
    val m = ci.methods[i]
    if m.isAbstract and not m.isStatic and not isObjectSigMethod(m) {
      val key = m.name + "|" + m.descriptor
      if not accKeys.contains(key) {
        accKeys.add(key)
        acc.add(m)
      }
    }
    i = i + 1
  }
  var k = 0
  while k < ci.interfaces.count {
    collectAbstractIfaceMethods(ctx, ci.interfaces[k], acc, accKeys, visited)
    k = k + 1
  }
}

/// Functional-interface (SAM) detection for lambda → JDK bridging: returns the
/// single abstract method of interface `ifaceBin` (a JVM binary name, e.g.
/// "java/lang/Runnable"), or None when the class is not loadable, is not an
/// interface, or does not have exactly one abstract method.
///
/// Practical subset of JLS §9.8 implemented: abstract instance methods are
/// collected from the interface and its transitive superinterfaces, deduped by
/// exact name + erased descriptor, with public-Object-signature redeclarations
/// (`equals(Object)`, `hashCode()`, `toString()`) excluded.  Out of scope
/// (conservatively yields None, never a wrong pick): generic superinterface
/// redeclarations whose erasures differ (two distinct entries survive dedup),
/// and return-type-covariant overrides across the hierarchy.
pub func findSamMethod(ctx: in AutoFfiCtx, ifaceBin: in String): Option[ClassMethod] {
  loadClass(ctx, ifaceBin.replace("/", "."))
  val idx = findCacheIdx(ctx, ifaceBin)
  if idx < 0 {
    return None
  }
  if not ctx.cacheVals[idx].isInterface {
    return None
  }
  val acc: List[ClassMethod] = newList()
  val accKeys: List[String] = newList()
  val visited: List[String] = newList()
  collectAbstractIfaceMethods(ctx, ifaceBin, acc, accKeys, visited)
  if acc.count == 1 {
    Some(value = acc[0])
  } else {
    None
  }
}

// Score one argument descriptor against one parameter descriptor with auto-FFI
// context.  Delegates the context-free cases to `scoreParamMatch`; for an
// otherwise-unmatched reference/reference pair, a verified IS-A match scores 4
// (ranking above the blind fallback, below an exact match at 10) and an
// unverifiable pair scores 1 (permissive — the JVM verifier enforces the true
// constraint at class-load).  `argIsNarrowedSliceErasure` is threaded straight
// through to `scoreParamMatch` (#6745) — see that function's doc comment.
func scoreParam(ctx: in AutoFfiCtx, argDesc: in String, paramDesc: in String, argIsNarrowedSliceErasure: in Bool): Int {
  val base = scoreParamMatch(argDesc, paramDesc, argIsNarrowedSliceErasure)
  if base >= 0 {
    return base
  }
  // A Lyric lambda argument (the package's synthesized `Lyric$Lambda` iface)
  // is bridgeable to exactly the functional-interface parameters: score a
  // confirmed SAM target at 8 (above verified IS-A at 4, below exact at 10)
  // and reject a loadable non-functional target outright — a `Lyric$Lambda`
  // closure can never satisfy any other reference type, and the pre-SAM
  // permissive score of 1 only ever produced VerifyError bytecode.  A target
  // whose metadata is unavailable keeps the legacy permissive 1.
  // Object-typed parameters never reach here (`scoreParamMatch` scored 3).
  if isLyricLambdaDesc(argDesc) and paramDesc.startsWith("L") {
    val samBin = refDescToBinary(paramDesc)
    if samBin.length > 0 {
      loadClass(ctx, samBin.replace("/", "."))
      if findCacheIdx(ctx, samBin) < 0 {
        return 1
      }
      match findSamMethod(ctx, samBin) {
        case Some(_) -> return 8
        case None -> return -1
      }
    }
  }
  if argDesc.startsWith("L") and paramDesc.startsWith("L") {
    val fromBin = refDescToBinary(argDesc)
    val toBin = refDescToBinary(paramDesc)
    if fromBin.length > 0 and toBin.length > 0 and isAssignableRef(ctx, fromBin, toBin) {
      return 4
    }
    return 1
  }
  return -1
}

// True when position `i` of `narrowedFlags` is set.  `narrowedFlags` may be
// shorter than the argument list (in particular, empty) for any caller that
// never narrows a slice-erasure descriptor for scoring — those positions are
// simply "not narrowed", never a bounds error.
func narrowedAt(narrowedFlags: in List[Bool], i: in Int): Bool {
  if i < narrowedFlags.count {
    narrowedFlags[i]
  } else {
    false
  }
}

// Score a method against a list of argument descriptor strings.
// Returns -1 for incompatible, else the sum of per-parameter scores.
// `narrowedFlags[i]` (#6745) is true exactly when `argDescs[i]` is a
// SCORE-ONLY primitive-array descriptor synthesized by `ffiScoreDescFor` from
// a `slice[T]` argument's real `[Ljava/lang/Object;` erasure — see
// `scoreParamMatch`'s doc comment.  Pass an empty list (or a list of `false`)
// when `argDescs` are all genuine, unnarrowed descriptors.
func scoreMethod(
  ctx: in AutoFfiCtx,
  method: in ClassMethod,
  argDescs: in List[String],
  wantStatic: in Bool,
  narrowedFlags: in List[Bool],
): Int {
  if wantStatic and not method.isStatic {
    return -1
  }
  // Converse rejection (#6765): a STATIC method must never satisfy an
  // instance-call site.  Without this, an instance lookup (wantStatic =
  // false) could select a same-named static method that outscores every
  // genuine instance overload (e.g. `Thread.sleep(long)` for `t.sleep(1000L)`
  // against a `Thread`-typed receiver with no instance `sleep`), and the
  // caller then unconditionally emits `invokevirtual`/`invokeinterface`
  // against a static method's descriptor — invalid bytecode that fails
  // verification (`IncompatibleClassChangeError`) at first execution instead
  // of failing to resolve at compile time.
  if not wantStatic and method.isStatic {
    return -1
  }
  val params = parseDescriptorParams(method.descriptor)
  if params.count != argDescs.count {
    return -1
  }
  var total = 0
  var i = 0
  while i < params.count {
    val s = scoreParam(ctx, argDescs[i], params[i], narrowedAt(narrowedFlags, i))
    if s < 0 {
      return -1
    }
    total = total + s
    i = i + 1
  }
  total
}

// True when `desc` is the erased Lyric slice representation used for a
// `slice[T]` argument (`Object[]`, per `typeExprToJvm`'s `TSlice` erasure in
// `jvm/codegen/01_types.l`).
func isErasedSliceDesc(desc: in String): Bool {
  desc == "[Ljava/lang/Object;"
}

// Panics with a compile-time diagnostic when 2+ candidates tied at the
// winning score bind the SAME `slice[T]` argument position to DIFFERENT
// primitive array parameter types.  `scoreParamMatch`'s generalization (any
// of the 8 JVM primitive-array descriptors scores equally against an erased
// `slice[T]` argument) means a JDK overload family differing only by
// primitive element type — `String(byte[])` vs `String(char[])`,
// `Arrays.hashCode(int[])` vs `Arrays.hashCode(long[])`, and dozens of
// similar `java.util.Arrays` families — would otherwise tie and silently
// resolve to whichever overload happens to appear first in the parsed class
// metadata, not the caller's actual intent.  A Lyric `slice[T]` erases to
// `Object[]` before this resolver ever sees it, with no element-type
// information surviving to disambiguate correctly here, so refusing with a
// diagnostic is the honest alternative to silently guessing.
func checkPrimitiveArraySliceAmbiguity(
  what: in String,
  argDescs: in List[String],
  candidates: in List[ClassMethod],
  scores: in List[Int],
  bestScore: in Int,
): Unit {
  var argIdx = 0
  while argIdx < argDescs.count {
    if isErasedSliceDesc(argDescs[argIdx]) {
      val seenTypes: List[String] = newList()
      var j = 0
      while j < candidates.count {
        if scores[j] == bestScore {
          val params = parseDescriptorParams(candidates[j].descriptor)
          if argIdx < params.count {
            val pd = params[argIdx]
            if isPrimitiveArrayDesc(pd) and not seenTypes.contains(pd) {
              seenTypes.add(pd)
            }
          }
        }
        j = j + 1
      }
      if seenTypes.count > 1 {
        panic(
          "JVM auto-FFI: ambiguous overload for '" + what +
            "' — a Lyric slice[T] argument matches more than one primitive array parameter type with equal score, and the erased slice[T] representation carries no element-type information to disambiguate. Use a differently-shaped call, or bind the target member explicitly (e.g. @externTarget), to select an unambiguous overload."
        )
      }
    }
    argIdx = argIdx + 1
  }
}

/// Find the best-matching method in `ci` for the given name and argument
/// descriptor strings.  Each element of `argDescs` is a JVM type descriptor
/// produced by `jvmTypeToDescStr` in Jvm.Codegen.  `narrowedFlags` (#6745) is
/// the parallel slice-erasure-narrowing list `scoreMethod` expects — pass an
/// empty list when `argDescs` are all genuine, unnarrowed descriptors (e.g.
/// F0015-J signature verification).
pub func findBestMethod(
  ctx: in AutoFfiCtx,
  ci: in ClassInfo,
  methodName: in String,
  argDescs: in List[String],
  wantStatic: in Bool,
  narrowedFlags: in List[Bool],
): Option[ClassMethod] {
  val candidates: List[ClassMethod] = newList()
  val scores: List[Int] = newList()
  var best: Option[ClassMethod] = None
  var bestScore: Int = -1
  var i = 0
  while i < ci.methods.count {
    val m = ci.methods[i]
    if m.name == methodName {
      val s = scoreMethod(ctx, m, argDescs, wantStatic, narrowedFlags)
      if s >= 0 {
        candidates.add(m)
        scores.add(s)
        if s > bestScore {
          bestScore = s
          best = Some(value = m)
        }
      }
    }
    i = i + 1
  }
  if bestScore >= 0 {
    checkPrimitiveArraySliceAmbiguity(ci.binaryName + "." + methodName, argDescs, candidates, scores, bestScore)
  }
  best
}

/// Find the best-matching constructor in `ci` for the given argument descriptor
/// strings.  Searches the `constructors` list (public `<init>` entries).
/// `narrowedFlags` (#6745): see `findBestMethod`.
pub func findBestConstructor(
  ctx: in AutoFfiCtx,
  ci: in ClassInfo,
  argDescs: in List[String],
  narrowedFlags: in List[Bool],
): Option[ClassMethod] {
  val candidates: List[ClassMethod] = newList()
  val scores: List[Int] = newList()
  var best: Option[ClassMethod] = None
  var bestScore: Int = -1
  var i = 0
  while i < ci.constructors.count {
    val m = ci.constructors[i]
    val s = scoreMethod(ctx, m, argDescs, false, narrowedFlags)
    // Explicit `s >= 0` mirrors `scoreAndGetSuper` / `findBestInstanceMethod`:
    // negative means "no match" per the `scoreMethod` convention.  The
    // initialisation of `bestScore = -1` provides an equivalent implicit guard
    // today, but the explicit form is more robust if the sentinel ever shifts
    // (e.g. scoreMethod returning 0 for no-match in a future refactor) (#2226).
    if s >= 0 {
      candidates.add(m)
      scores.add(s)
      if s > bestScore {
        bestScore = s
        best = Some(value = m)
      }
    }
    i = i + 1
  }
  if bestScore >= 0 {
    checkPrimitiveArraySliceAmbiguity(ci.binaryName + ".<init>", argDescs, candidates, scores, bestScore)
  }
  best
}

// Returns the cache index for `binaryName` (e.g. "java/lang/Math"), or -1.
func findCacheIdx(autoFfi: in AutoFfiCtx, binaryName: in String): Int {
  var i = 0
  while i < autoFfi.cacheKeys.count {
    if autoFfi.cacheKeys[i] == binaryName {
      return i
    }
    i = i + 1
  }
  -1
}

// Score instance methods of `sci` for the given name and args, appending each
// compatible (method, score) pair to the accumulator lists.  Returns
// `sci.superName` for the next chain iteration.
// `sci` is received as a function parameter — the only stage-0-safe way to
// access fields of a cross-package record type that arrived via an Option match.
func scoreAndGetSuper(
  ctx: in AutoFfiCtx,
  sci: in ClassInfo,
  methodName: in String,
  argDescs: in List[String],
  allMethods: in List[ClassMethod],
  allScores: in List[Int],
  narrowedFlags: in List[Bool],
): String {
  var j = 0
  while j < sci.methods.count {
    val m = sci.methods[j]
    if m.name == methodName {
      val s = scoreMethod(ctx, m, argDescs, false, narrowedFlags)
      if s >= 0 {
        allMethods.add(m)
        allScores.add(s)
      }
    }
    j = j + 1
  }
  sci.superName
}

// True when `needle` already appears in `haystack`.  Used by
// `scoreInterfacesRec` to guard against re-scoring the same interface twice
// under diamond inheritance (e.g. two sibling interfaces that both extend a
// common ancestor) — real-world APIs like Lettuce's `RedisCommands` extend
// 15+ sibling command interfaces, so without this guard a shared ancestor
// would otherwise produce duplicate candidates and a false-positive
// ambiguity warning from `checkPrimitiveArraySliceAmbiguity`.
func binNameSeen(haystack: in List[String], needle: in String): Bool {
  var i = 0
  while i < haystack.count {
    if haystack[i] == needle {
      return true
    }
    i = i + 1
  }
  false
}

// Recursively score `methodName` against `ifaceBin` and every interface it
// (transitively) extends.  A class's own `superName` chain only follows
// single inheritance (JVMS `super_class`); an interface's *extends* list is
// `ClassInfo.interfaces` instead, and Java interfaces support extending
// several parents at once, so this needs its own walk rather than reusing
// `scoreAndGetSuper`'s single-parent loop.  Needed because a method is often
// declared on a narrower sibling interface rather than the one an extern
// type is actually bound to — e.g. `io.lettuce.core.api.sync.RedisCommands`
// (the umbrella interface `Session.Kernel.Jvm`'s `RedisStoreHandle` stores)
// declares no `get`/`set`/`setex`/`del`/`expire` methods of its own; they
// live one level down on `RedisStringCommands`/`RedisKeyCommands`.  The
// *emitted* `invokeinterface` still names the original receiver's interface
// as the constant-pool owner (see `lowerAutoFfiInstanceCall`) — that is
// intentional and correct: JVMS 5.4.3.4's interface-method-resolution
// algorithm itself searches superinterfaces at link time, so only the
// compile-time *lookup* (finding the descriptor to type-check and encode
// the call against) needs this extra walk, not the bytecode's owner field.
func scoreInterfacesRec(
  autoFfi: in AutoFfiCtx,
  ifaceBin: in String,
  methodName: in String,
  argDescs: in List[String],
  allMethods: in List[ClassMethod],
  allScores: in List[Int],
  visited: in List[String],
  narrowedFlags: in List[Bool],
): Unit {
  if binNameSeen(visited, ifaceBin) {
    return
  }
  visited.add(ifaceBin)
  loadClass(autoFfi, ifaceBin.replace("/", "."))
  val idx = findCacheIdx(autoFfi, ifaceBin)
  if idx < 0 {
    return
  }
  val ici = autoFfi.cacheVals[idx]
  var j = 0
  while j < ici.methods.count {
    val m = ici.methods[j]
    if m.name == methodName {
      val s = scoreMethod(autoFfi, m, argDescs, false, narrowedFlags)
      if s >= 0 {
        allMethods.add(m)
        allScores.add(s)
      }
    }
    j = j + 1
  }
  var k = 0
  while k < ici.interfaces.count {
    scoreInterfacesRec(autoFfi, ici.interfaces[k], methodName, argDescs, allMethods, allScores, visited, narrowedFlags)
    k = k + 1
  }
}

/// The name of every public instance method of `javaFqn`, its superclasses and
/// its interfaces, transitively (the set `findBestInstanceMethod` can resolve
/// a call on a receiver of that class against).  The type checker uses it to
/// tell a `String` method call that names no `java.lang.String` method from
/// one auto-FFI resolves (#7204).
pub func instanceMethodNames(ctx: in AutoFfiCtx, javaFqn: in String): List[String] {
  val names: List[String] = newList()
  val seen: List[String] = newList()
  val pending: List[String] = newList()
  pending.add(javaFqn.replace(".", "/"))
  var next = 0
  while next < pending.count {
    val bin = pending[next]
    next = next + 1
    if not seen.contains(bin) {
      seen.add(bin)
      match loadClass(ctx, bin.replace("/", ".")) {
        case Some(ci) -> {
          var mi = 0
          while mi < ci.methods.count {
            val m = ci.methods[mi]
            if not m.isStatic and not names.contains(m.name) {
              names.add(m.name)
            }
            mi = mi + 1
          }
          if ci.superName != "" {
            pending.add(ci.superName)
          }
          var ii = 0
          while ii < ci.interfaces.count {
            pending.add(ci.interfaces[ii])
            ii = ii + 1
          }
        }
        case None -> {
        }
      }
    }
  }
  names
}

/// Find the best-matching instance method in `ci`, walking up the superclass
/// chain when the method is declared in a superclass (e.g. `length()` on
/// `StringBuilder` is declared in `AbstractStringBuilder`), and recursively
/// through every (transitively) extended interface — both `ci`'s own
/// `interfaces` list and each superclass's — since interface method lookup
/// doesn't follow the single-parent `superName` chain (see
/// `scoreInterfacesRec`).
///
/// Uses the parallel-list cache to avoid the stage-0 Option[ClassInfo]
/// match-arm binding bug: each superclass is loaded into the cache via
/// `loadClass`, then accessed directly via `cacheVals[idx]` and passed to
/// `scoreAndGetSuper` as a function parameter — the known-safe pattern.
pub func findBestInstanceMethod(
  autoFfi: in AutoFfiCtx,
  ci: in ClassInfo,
  methodName: in String,
  argDescs: in List[String],
  narrowedFlags: in List[Bool],
): Option[ClassMethod] {
  val allMethods: List[ClassMethod] = newList()
  val allScores: List[Int] = newList()
  val visitedIfaces: List[String] = newList()
  visitedIfaces.add(ci.binaryName)

  // Score the declared class directly (ci is a function parameter — safe).
  var i = 0
  while i < ci.methods.count {
    val m = ci.methods[i]
    if m.name == methodName {
      val s = scoreMethod(autoFfi, m, argDescs, false, narrowedFlags)
      if s >= 0 {
        allMethods.add(m)
        allScores.add(s)
      }
    }
    i = i + 1
  }

  // `ci` may itself be an interface (e.g. `io.lettuce.core.api.sync.
  // RedisCommands`) whose own class file declares none of the methods
  // reachable through it — those live on the (possibly several) interfaces
  // it extends.  Walk `ci.interfaces` transitively before the superclass
  // chain below (see `scoreInterfacesRec`).
  var ifI = 0
  while ifI < ci.interfaces.count {
    scoreInterfacesRec(
      autoFfi,
      ci.interfaces[ifI],
      methodName,
      argDescs,
      allMethods,
      allScores,
      visitedIfaces,
      narrowedFlags
    )
    ifI = ifI + 1
  }

  // Walk the superclass chain.  Each iteration:
  //   1. Calls loadClass to populate the parallel-list cache.
  //   2. Locates the entry by key scan (avoids Option[ClassInfo] binding).
  //   3. Passes cacheVals[idx] directly to scoreAndGetSuper as a function
  //      argument — the known-safe pattern for cross-package record types
  //      under stage-0 (which drops bindings accessed in block bodies).
  //   4. Also walks that superclass's own directly-implemented interfaces
  //      transitively (a concrete class can implement interfaces the
  //      auto-FFI receiver's own declared type never mentions).
  //
  // The walk continues all the way up to (and including) `java/lang/Object`
  // (#2219): `ClassInfo.superName` is "" for Object itself (see
  // `class_reader.l`), so the loop terminates naturally once Object has been
  // scored — no explicit `java/lang/Object` cutoff is needed.  Before this
  // fix, methods declared *only* on Object and never overridden anywhere in
  // the chain (`getClass()`, `notify()`, `notifyAll()`, `wait()`) were
  // invisible to the resolver.
  var superBin = ci.superName
  while superBin.length > 0 {
    val superFqn = superBin.replace("/", ".")
    loadClass(autoFfi, superFqn)
    // populate cache; return value intentionally unused
    val superIdx = findCacheIdx(autoFfi, superBin)
    var nextSuper = ""
    if superIdx >= 0 {
      val sci = autoFfi.cacheVals[superIdx]
      nextSuper = scoreAndGetSuper(autoFfi, sci, methodName, argDescs, allMethods, allScores, narrowedFlags)
      var siI = 0
      while siI < sci.interfaces.count {
        scoreInterfacesRec(
          autoFfi,
          sci.interfaces[siI],
          methodName,
          argDescs,
          allMethods,
          allScores,
          visitedIfaces,
          narrowedFlags
        )
        siI = siI + 1
      }
    }
    superBin = nextSuper
  }

  // Pick the best candidate from all collected methods.
  var best: Option[ClassMethod] = None
  var bestScore: Int = -1
  var k = 0
  while k < allMethods.count {
    if allScores[k] > bestScore {
      bestScore = allScores[k]
      best = Some(value = allMethods[k])
    }
    k = k + 1
  }
  if bestScore >= 0 {
    checkPrimitiveArraySliceAmbiguity(ci.binaryName + "." + methodName, argDescs, allMethods, allScores, bestScore)
  }
  best
}

// Locate a public STATIC field named `fieldName` on `ci` or a superclass.
// Exact-name match, no overloads (JVMS forbids same-name fields in one class);
// the declared class wins over inherited fields.  Lets the codegen resolve JDK
// constants (`System.out`, `Duration.ZERO`, `System.in`) as `getstatic` where
// method resolution finds nothing.
pub func findStaticField(autoFfi: in AutoFfiCtx, ci: in ClassInfo, fieldName: in String): Option[ClassMethod] {
  match fieldInClass(ci, fieldName) {
    case Some(f) -> {
      return Some(value = f)
    }
    case None -> ()
  }
  // Walk the superclass chain through the cache (same shape as
  // findBestInstanceMethod; fields on java/lang/Object don't exist, so the
  // Object cutoff loses nothing here).
  var superBin = ci.superName
  while superBin.length > 0 and superBin != "java/lang/Object" {
    val superFqn = superBin.replace("/", ".")
    loadClass(autoFfi, superFqn)
    val superIdx = findCacheIdx(autoFfi, superBin)
    if superIdx < 0 {
      return None
    }
    match fieldInClass(autoFfi.cacheVals[superIdx], fieldName) {
      case Some(f) -> {
        return Some(value = f)
      }
      case None -> ()
    }
    superBin = superNameOf(autoFfi.cacheVals[superIdx])
  }
  None
}

// Locate a public field (static or instance) named `fieldName` on `ci` or a superclass.  `ClassInfo.fields` holds the public
// fields only; the caller names `ci`, not the declaring class, as the owner (the JVM resolves a field on its superclasses).
pub func findHostField(autoFfi: in AutoFfiCtx, ci: in ClassInfo, fieldName: in String): Option[ClassMethod] {
  var i = 0
  while i < ci.fields.count {
    if ci.fields[i].name == fieldName {
      return Some(value = ci.fields[i])
    }
    i = i + 1
  }
  var superBin = ci.superName
  while superBin.length > 0 and superBin != "java/lang/Object" {
    loadClass(autoFfi, superBin.replace("/", "."))
    val superIdx = findCacheIdx(autoFfi, superBin)
    if superIdx < 0 {
      return None
    }
    val sup = autoFfi.cacheVals[superIdx]
    var j = 0
    while j < sup.fields.count {
      if sup.fields[j].name == fieldName {
        return Some(value = sup.fields[j])
      }
      j = j + 1
    }
    superBin = superNameOf(sup)
  }
  None
}

// The declared static field named `fieldName` on exactly this class, if any.
func fieldInClass(ci: in ClassInfo, fieldName: in String): Option[ClassMethod] {
  var i = 0
  while i < ci.fields.count {
    val f = ci.fields[i]
    if f.name == fieldName and f.isStatic {
      return Some(value = f)
    }
    i = i + 1
  }
  None
}

// Superclass accessor kept as a function so the record field is read off a
// direct argument (the stage-0-safe pattern for cross-package record types).
func superNameOf(ci: in ClassInfo): String {
  ci.superName
}

// Outcome of resolving a declared `@externTarget` signature against real JDK
// class metadata (F0015-J, #6745).  `classFound = false` means the target
// class is absent from the metadata index (non-JDK type, or no JDK/Maven
// metadata available at all) — the caller treats this as "pass, nothing to
// verify" and keeps emitting the declared signature unchanged, same as
// before.  `classFound = true` with `method = None` means the class WAS
// found but no overload matches the declared descriptors — the caller panics
// with an F0015-J diagnostic.  `classFound = true` with `method = Some(m)`
// is a genuine match: `m.descriptor` is the ACTUAL resolved overload, which
// the caller must emit the call against — `findBestMethod`/
// `findBestConstructor` score with numeric-widening/Object-boxing tolerance,
// so a declared `Int` parameter can validate against a real
// `long`/`double`/`Object` overload; emitting the DECLARED (un-widened)
// descriptor for such a call would encode a method reference nothing in the
// JDK actually has, even though F0015-J just "verified" the signature.
pub record ExternTargetResolution {
  classFound: Bool
  method: Option[ClassMethod]
}

// Resolve a declared @externTarget signature against JDK class metadata.
// See `ExternTargetResolution` for how callers should interpret the result.
//
// Extracted as a top-level function so callers (lowerExternTargetBody in
// jvm/codegen/04_calls.l) avoid the stage-0 `case Some(ci) -> { block }` binding
// bug for cross-package record types: the Option[ClassInfo] match is kept inside
// this function, which stage-0 compiles correctly when the bound value is passed
// directly as a function argument rather than used in an outer block body.
pub func resolveExternTargetJvm(
  ctx: in AutoFfiCtx,
  javaFqn: in String,
  methodName: in String,
  argDescs: in List[String],
  wantStatic: in Bool,
): ExternTargetResolution {
  match loadClass(ctx, javaFqn) {
    case None -> ExternTargetResolution(classFound = false, method = None)
    case Some(ci) -> {
      // `argDescs` here are the DECLARED @externTarget descriptors, never a
      // narrowed slice-erasure score descriptor, so `narrowedFlags` is empty
      // (see `findBestMethod`/`findBestConstructor`'s doc comments).
      val resolved = if methodName == "new" {
        findBestConstructor(ctx, ci, argDescs, newList())
      } else {
        findBestMethod(ctx, ci, methodName, argDescs, wantStatic, newList())
      }
      ExternTargetResolution(classFound = true, method = resolved)
    }
  }
}

// ── The iteration protocol of a host class (D302) ────────────────────────────
//
// What a `for` over an `extern type` binds depends on how the JVM class
// reaches `java.lang.Iterable`: `Iterable<T>` through its generic `Signature`
// (the elements are `T`, written over the class's own type parameters), or
// only the erased interface (a raw use, or a class with no generic signature:
// the elements are `Object`).  The walk substitutes the class's type
// arguments through `Collection<E>`, `Set<E>`, the superclass chain and so
// on, like the CLR walk in `Msil.MetadataReader.iterProtocolOfExtern`.
pub record JvmIterSig {
  // The class reaches `java.lang.Iterable`.
  found: Bool
  // It does so with a type argument; `elem` is that argument.
  typed: Bool
  elem: GenSig
  // A class on the way could not be loaded, so "not found" is not a verdict.
  unresolved: Bool
}

func jvmIterNotFound(): JvmIterSig {
  JvmIterSig(found = false, typed = false, elem = GSWild, unresolved = false)
}

func jvmIterUnresolved(): JvmIterSig {
  JvmIterSig(found = false, typed = false, elem = GSWild, unresolved = true)
}

func substGenSig(sig: in GenSig, names: in List[String], args: in List[GenSig]): GenSig {
  match sig {
    case GSVar(n) -> {
      var i = 0
      while i < names.count {
        if names[i] == n and i < args.count {
          return args[i]
        }
        i = i + 1
      }
      GSWild
    }
    case GSClass(n, a) -> {
      val result: List[GenSig] = newList()
      for x in a {
        result.add(substGenSig(x, names, args))
      }
      GSClass(name = n, args = result)
    }
    case GSArray(e) -> GSArray(elem = substGenSig(e, names, args))
    case GSWild -> GSWild
  }
}

func jvmIterWalk(ctx: in AutoFfiCtx, binaryName: in String, args: in List[GenSig], depth: in Int): JvmIterSig {
  if binaryName == "java/lang/Iterable" {
    return if args.count == 1 {
      JvmIterSig(found = true, typed = true, elem = args[0], unresolved = false)
    } else {
      JvmIterSig(found = true, typed = false, elem = GSWild, unresolved = false)
    }
  }
  if depth > 16 {
    return jvmIterUnresolved()
  }
  val ci = match loadClass(ctx, binaryName) { case Some(c) -> c; case None -> return jvmIterUnresolved() }
  val supers: List[GenSig] = newList()
  if ci.signature.length > 0 {
    val cs = parseClassSignature(ci.signature)
    val raw = args.count != cs.typeParams.count
    for sup in cs.supers {
      if raw {
        match sup {
          case GSClass(n, _) -> supers.add(GSClass(name = n, args = newList()))
          case other -> supers.add(other)
        }
      } else {
        supers.add(substGenSig(sup, cs.typeParams, args))
      }
    }
  } else {
    if ci.superName.length > 0 {
      supers.add(GSClass(name = ci.superName, args = newList()))
    }
    for iface in ci.interfaces {
      supers.add(GSClass(name = iface, args = newList()))
    }
  }
  var best = jvmIterNotFound()
  var anyUnresolved = false
  for sup in supers {
    match sup {
      case GSClass(n, a) -> {
        val step = jvmIterWalk(ctx, n, a, depth + 1)
        if step.typed {
          return step
        }
        if step.found {
          best = step
        }
        if step.unresolved {
          anyUnresolved = true
        }
      }
      case _ -> ()
    }
  }
  if not best.found and anyUnresolved {
    return jvmIterUnresolved()
  }
  best
}

/// Every supertype (superclass chain and interfaces, transitively) of the JVM
/// class `binaryName` (`java/io/ByteArrayInputStream`), as dotted host names
/// (`java.io.InputStream`), nearest first (docs/70 5.3, #8787).  None when the
/// class or one of its supertypes cannot be loaded, so a missing classpath is
/// "cannot say", not "no supertypes".
pub func hostSupertypesOfExternJvm(ctx: in AutoFfiCtx, binaryName: in String): Option[List[String]] {
  val acc: List[String] = newList()
  val queue: List[String] = newList()
  queue.add(binaryName)
  var qi = 0
  while qi < queue.count and qi < 256 {
    val cur = queue[qi]
    qi = qi + 1
    val ci = match loadClass(ctx, cur) { case Some(c) -> c; case None -> return None }
    val direct: List[String] = newList()
    if ci.superName.length > 0 {
      direct.add(ci.superName)
    }
    for iface in ci.interfaces {
      direct.add(iface)
    }
    for d in direct {
      val dotted = d.replace("/", ".")
      if not acc.contains(dotted) {
        acc.add(dotted)
        queue.add(d)
      }
    }
  }
  Some(value = acc)
}

/// One overload of a host member as `hostMemberSigDescsOfExternJvm` reports it
/// (D387): whether it is static, its parameter descriptors and its result
/// descriptor (`V` for `void`, the field descriptor for a field).
pub record JvmMemberSigDesc {
  isStatic: Bool
  params: List[String]
  ret: String
  /// A public field found by a property lookup, not a method.
  isField: Bool = false
}

/// The overloads of `member` on `binaryName` and every supertype with their
/// parameters, as `hostMemberDescsOfExternJvm` finds them.  `new` is the class's
/// own constructors.  None when the class or a supertype cannot be loaded.
pub func hostMemberSigDescsOfExternJvm(
  ctx: in AutoFfiCtx,
  binaryName: in String,
  member: in String,
  argc: in Int,
  isProperty: in Bool,
): Option[List[JvmMemberSigDesc]] {
  val chain: List[String] = newList()
  chain.add(binaryName)
  val isCtor = member == "new" and not isProperty
  if not isCtor {
    match hostSupertypesOfExternJvm(ctx, binaryName) {
      case Some(supers) -> {
        for sup in supers {
          chain.add(sup)
        }
      }
      case None -> return None
    }
  }
  val found: List[JvmMemberSigDesc] = newList()
  for cur in chain {
    val ci = match loadClass(ctx, cur) { case Some(c) -> c; case None -> return None }
    if isProperty {
      for f in ci.fields {
        if f.name == member {
          found.add(
            JvmMemberSigDesc(isStatic = f.isStatic, params = newList(), ret = f.descriptor, isField = true)
          )
        }
      }
    } else if isCtor {
      for m in ci.constructors {
        val ps = parseDescriptorParams(m.descriptor)
        if ps.count == argc {
          found.add(JvmMemberSigDesc(isStatic = true, params = ps, ret = "L" + binaryName.replace(".", "/") + ";"))
        }
      }
    } else {
      for m in ci.methods {
        val ps = parseDescriptorParams(m.descriptor)
        if m.name == member and ps.count == argc {
          var close = 0
          while close < m.descriptor.length and Str.charAtOrReplacement(m.descriptor, close) != ')' {
            close = close + 1
          }
          found.add(
            JvmMemberSigDesc(
              isStatic = m.isStatic,
              params = ps,
              ret = m.descriptor.substring(close + 1, m.descriptor.length - close - 1)
            )
          )
        }
      }
    }
  }
  Some(value = found)
}

/// The result descriptors of the members of `binaryName` named `member`,
/// looked up on the class and every supertype (docs/70 5.3): methods taking
/// `argc` arguments, or, with `isProperty`, public fields of that name (the
/// field descriptor).  One entry per candidate overload, `V` for `void`.  None
/// when the class or a supertype cannot be loaded; an empty list means no
/// member of that shape was found.
pub func hostMemberDescsOfExternJvm(
  ctx: in AutoFfiCtx,
  binaryName: in String,
  member: in String,
  argc: in Int,
  isProperty: in Bool,
): Option[List[String]] {
  val chain: List[String] = newList()
  chain.add(binaryName)
  match hostSupertypesOfExternJvm(ctx, binaryName) {
    case Some(supers) -> {
      for sup in supers {
        chain.add(sup)
      }
    }
    case None -> return None
  }
  val found: List[String] = newList()
  for cur in chain {
    val ci = match loadClass(ctx, cur) { case Some(c) -> c; case None -> return None }
    if isProperty {
      for f in ci.fields {
        if f.name == member {
          found.add(f.descriptor)
        }
      }
    } else {
      for m in ci.methods {
        if m.name == member and parseDescriptorParams(m.descriptor).count == argc {
          var close = 0
          while close < m.descriptor.length and Str.charAtOrReplacement(m.descriptor, close) != ')' {
            close = close + 1
          }
          found.add(m.descriptor.substring(close + 1, m.descriptor.length - close - 1))
        }
      }
    }
  }
  Some(value = found)
}

/// How the JVM class an `extern type` spells (`clrName`, a dotted or slashed
/// binary name, with `arity` type parameters) iterates.  The element is
/// written over `GSVar("#i")` for the i-th type parameter.  A class whose
/// type parameter count differs from a non-zero `arity` is `unresolved`; an
/// `arity` of 0 on a generic class is a raw use, whose elements are `Object`.
pub func iterProtocolOfExternJvm(ctx: in AutoFfiCtx, clrName: in String, arity: in Int): JvmIterSig {
  val root = match loadClass(ctx, clrName) { case Some(c) -> c; case None -> return jvmIterUnresolved() }
  val names: List[String] = if root.signature.length > 0 {
    parseClassSignature(root.signature).typeParams
  } else {
    newList()
  }
  val args: List[GenSig] = newList()
  if names.count == arity {
    var i = 0
    while i < arity {
      args.add(GSVar(name = "#" + toString(i)))
      i = i + 1
    }
    jvmIterWalk(ctx, root.binaryName, args, 0)
  } else if arity == 0 {
    jvmIterWalk(ctx, root.binaryName, args, 0)
  } else {
    jvmIterUnresolved()
  }
}

//! llvm/bridge.l — Lyric.LlvmBridge: the native compilation pipeline (N6.1).
//!
//! Public entry point that chains the self-hosted front/middle end to a
//! runnable native binary: parse → cfg erasure (target.native) → alias
//! rewrite → typecheck → modecheck → contract elaboration →
//! `?`-propagation → derives → mono → weave → reachability over the
//! bundled stdlib → `Lyric.LlvmCodegen.codegenNativeBundle` →
//! `Lyric.LlvmLowering.lowerNativePackage` → write `.ll` → clang (D-N-001).
//! `--triple wasm32-wasi` links with the wasi-sdk's clang and the wasm32
//! `lyric_rt` archive instead (no `-lpthread`/`-ldl`; docs/35 W2).
//!
//! Bundling model: like `Jvm.Bridge.compileToJarBundled`, the user
//! package plus the transitive closure of its stdlib imports compile
//! into ONE module — but at *function* granularity: only functions
//! reachable from the user package's own functions are lowered, so a
//! stdlib package whose unreached functions use not-yet-lowered
//! constructs (records, match, generics) does not block a scalar
//! program.  A reachable function that the Phase N1 codegen cannot
//! lower fails the build with a construct-naming diagnostic.
//!
//! clang is the universal driver (D-N-001/D-N-009): it optimises,
//! assembles, and links `lyric_rt.a` + libm + libpthread.  When clang
//! is missing the `.ll` is left next to the requested output and the
//! diagnostic names it, so the user can drive clang manually.
package Lyric.LlvmBridge

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.String as Str
import Std.Parse as Parse
import Lyric.BuildDefines as BD
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Lyric.Lexer
import Lyric.Parser
import Lyric.NativeStdlibCache as NativeStdlibCache
import Lyric.TypeChecker
import Lyric.ModeChecker
import Lyric.ContractElaborator
import Lyric.Cfg as Cfg
import Lyric.Weaver as Weaver
import Lyric.WireExpand as WireExpand
import Lyric.PluginExpand as PluginExpand
import Lyric.Derives
import Lyric.CallsiteExpand.{preName, bodyName, expandEntries}
import Lyric.Pipeline
import Lyric.ImplDefaults as ImplDefaults
import Lyric.IfaceBuild as IfaceBuild
import Lyric.Iface
import Lyric.VerifierIface.{PackageProofs}
import Lyric.SelfFields as SelfFields
import Lyric.DiagnosticUtil as DiagUtil
import Lyric.LlvmTypes
import Lyric.LlvmIr
import Lyric.LlvmPrebuilt
import Lyric.LlvmCodegen
import Lyric.LlvmLowering
import Lyric.LlvmTir as LlvmTir
import Lyric.Tir.Build as TirBuild
import Lyric.Resolve as Resolve
import Lyric.Symbols
import Lyric.Tir as Tir
import Lyric.Tir.Mono as TirMono
import Lyric.WasmGlue
import Lyric.ComponentGlue
import Lyric.Version as Ver
import Std.Hash as Hash
import Std.Encoding as Enc
import Std.Errors.{IOError}
import Lyric.AnnotationMetaEmit as Meta

func dottedPath(path: in ModulePath): String {
  pipeDottedPath(path)
}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Reachability walk (function granularity).
// ─────────────────────────────────────────────────────────────────────────────
// Collect the `callKeyOf` key of every call site in an expression tree.
func collectCallKeys(e: in Expr, acc: in List[String], rc: in Map[String, String]): Unit {
  match e.kind {
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(ex) -> collectCallKeys(ex, acc, rc)
          case ISText(_, _) -> {
          }
        }
        i = i + 1
      }
    }
    case EParen(inner) -> collectCallKeys(inner, acc, rc)
    case ETuple(exprs) -> collectExprListKeys(exprs, acc, rc)
    case EList(exprs) -> collectExprListKeys(exprs, acc, rc)
    case EIf(cond, thenB, elseB, _) -> {
      collectCallKeys(cond, acc, rc)
      collectEobKeys(thenB, acc, rc)
      match elseB {
        case Some(eb) -> collectEobKeys(eb, acc, rc)
        case None -> {
        }
      }
    }
    case EMatch(scrut, arms) -> {
      collectCallKeys(scrut, acc, rc)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> collectCallKeys(g, acc, rc)
          case None -> {
          }
        }
        collectEobKeys(arms[i].body, acc, rc)
        i = i + 1
      }
    }
    case EAwait(inner) -> collectCallKeys(inner, acc, rc)
    case EYield(inner) -> collectCallKeys(inner, acc, rc)
    case ESpawn(inner) -> collectCallKeys(inner, acc, rc)
    case ETry(inner) -> collectCallKeys(inner, acc, rc)
    case EOld(inner) -> collectCallKeys(inner, acc, rc)
    case ELambda(_, body) -> collectBlockKeys(body, acc, rc)
    case ECall(fn, args) -> {
      val key = callKeyOf(fn, args.count)
      if key.length > 0 {
        acc.add(key)
      }
      // `name[T](args)`: a call with explicit type arguments names `name`.
      match fn.kind {
        case EIndex(ir, _) -> match ir.kind {
          case EPath(ip) -> {
            if ip.segments.count == 1 {
              acc.add(ip.segments[0] + "/" + args.count.toString())
            } else if ip.segments.count > 1 {
              // `Pkg.f[T](args)` (#8282).
              acc.add(modulePathJoin(ip.segments) + "/" + args.count.toString())
              acc.add(ip.segments[ip.segments.count - 1] + "/" + args.count.toString())
            }
          }
          case _ -> {
          }
        }
        case ETypeApp(tf, _) -> match tf.kind {
          case EPath(tp) -> {
            if tp.segments.count == 1 {
              acc.add(tp.segments[0] + "/" + args.count.toString())
            } else if tp.segments.count > 1 {
              // `Pkg.f[T](args)` (#8282).
              acc.add(modulePathJoin(tp.segments) + "/" + args.count.toString())
              acc.add(tp.segments[tp.segments.count - 1] + "/" + args.count.toString())
            }
          }
          case _ -> {
          }
        }
        case _ -> {
        }
      }
      // A method-call receiver is an expression too (scalar methods
      // resolve without the registry, so an unresolvable key is fine).
      match fn.kind {
        case EMember(recv, memberName) -> {
          collectCallKeys(recv, acc, rc)
          // UFCS on a VALUE receiver (`cfg.identity.rawHandle()`) is
          // invisible to `callKeyOf` — it only resolves an `EMember` whose
          // receiver is itself a bare type/package `EPath` (the
          // `Type.method(args)` static-call shape), and this reachability
          // walk runs before codegen knows the receiver's static type, so
          // it can't construct the exact "TypeName.methodName" key an
          // extension-method-style declaration registers under. Fall back
          // to a bare member-name-only key: `registerFileFns` indexes such
          // a declaration's trailing segment too, so this still traces the
          // edge — over-inclusive (any same-named/arity method anywhere in
          // the bundle also matches) but never under-inclusive, mirroring
          // `Lyric.LlvmCodegen.lowerUfcsCall`'s own bare-name fallback.
          // The checker's class of the receiver (#8413) narrows which
          // same-named candidates this call can name; see `reachKey`.  It is
          // recorded only for a receiver that is a value, so its presence
          // also says the callee is a method, whatever the receiver's shape:
          // `client.retry.decide(n)` flattens to a dotted path like a
          // package-qualified call, and was traced as one only (#9136).
          val recvCls = mapGet(rc, recordCopySiteKey(recv.span))
          if key.length == 0 or isSome(recvCls) or isLocalLikeReceiver(recv) {
            val cls = match recvCls { case Some(c) -> "@" + c; case None -> "" }
            acc.add(memberName + "/" + (args.count + 1).toString() + cls)
          }
        }
        case _ -> {
        }
      }
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(_, value, _) -> collectCallKeys(value, acc, rc)
          case CAPositional(ex) -> collectCallKeys(ex, acc, rc)
        }
        i = i + 1
      }
    }
    case ETypeApp(fn, _) -> collectCallKeys(fn, acc, rc)
    case EIndex(receiver, indices) -> {
      collectCallKeys(receiver, acc, rc)
      collectExprListKeys(indices, acc, rc)
    }
    case EMember(recv, memberName) -> {
      collectCallKeys(recv, acc, rc)
      acc.add("v:" + memberName)
    }
    case EPath(p) -> {
      if p.segments.count > 0 {
        acc.add("v:" + p.segments[p.segments.count - 1])
      }
    }
    case EPropagate(inner) -> collectCallKeys(inner, acc, rc)
    case EPrefix(_, operand) -> collectCallKeys(operand, acc, rc)
    case EBinop(_, lhs, rhs) -> {
      collectCallKeys(lhs, acc, rc)
      collectCallKeys(rhs, acc, rc)
    }
    case EAssign(target, _, value) -> {
      collectCallKeys(target, acc, rc)
      collectCallKeys(value, acc, rc)
    }
    case EBlock(block) -> collectBlockKeys(block, acc, rc)
    case EUnsafe(block) -> collectBlockKeys(block, acc, rc)
    case _ -> {
    }
  }
}

/// A bare lower-case identifier receiver (`sb.append(x)`), or a field chain
/// on one (`client.retry.decide(n)`), is almost always a local or parameter,
/// but `callKeyOf` cannot tell it apart from a `pkg.func(args)` static call
/// and keys it as "sb.append/1", which names nothing. Such a call also gets
/// the bare member-name key so the method it actually dispatches to is traced
/// (#7257, #9136). Type and package heads are capitalised by convention and
/// keep the exact static-call key only, unless the checker recorded a class
/// for the receiver (`collectCallKeys`).
func isLocalLikeReceiver(recv: in Expr): Bool {
  match recv.kind {
    case EPath(p) -> {
      if p.segments.count == 0 {
        return false
      }
      val head = p.segments[0]
      head.length > 0 and head[0] >= 'a' and head[0] <= 'z'
    }
    // A field chain on such a head (`cfg.identity.rawHandle()`): a bundled
    // package has no receiver classes from the checker to say so.
    case EMember(inner, _) -> isLocalLikeReceiver(inner)
    case _ -> false
  }
}

func collectExprListKeys(exprs: in List[Expr], acc: in List[String], rc: in Map[String, String]): Unit {
  var i = 0
  while i < exprs.count {
    collectCallKeys(exprs[i], acc, rc)
    i = i + 1
  }
}

func collectEobKeys(eob: in ExprOrBlock, acc: in List[String], rc: in Map[String, String]): Unit {
  match eob {
    case EOBExpr(ex) -> collectCallKeys(ex, acc, rc)
    case EOBBlock(b) -> collectBlockKeys(b, acc, rc)
  }
}

func collectStmtKeys(s: in Statement, acc: in List[String], rc: in Map[String, String]): Unit {
  match s.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> collectCallKeys(init, acc, rc)
        case LBLet(_, _, init) -> collectCallKeys(init, acc, rc)
        case LBVar(_, _, init) -> {
          match init {
            case Some(ie) -> collectCallKeys(ie, acc, rc)
            case None -> {
            }
          }
        }
      }
    }
    case SAssign(target, _, value) -> {
      collectCallKeys(target, acc, rc)
      collectCallKeys(value, acc, rc)
    }
    case SReturn(value) -> match value { case Some(v) -> collectCallKeys(v, acc, rc); case None -> () }
    case SThrow(ex) -> collectCallKeys(ex, acc, rc)
    case STry(body, catches, finally_) -> {
      collectBlockKeys(body, acc, rc)
      var i = 0
      while i < catches.count {
        collectBlockKeys(catches[i].body, acc, rc)
        i = i + 1
      }
      match finally_ {
        case Some(fb) -> collectBlockKeys(fb, acc, rc)
        case None -> {
        }
      }
    }
    case SDefer(body) -> collectBlockKeys(body, acc, rc)
    case SScope(_, body) -> collectBlockKeys(body, acc, rc)
    case SFor(_, _, iter, body) -> {
      collectCallKeys(iter, acc, rc)
      collectBlockKeys(body, acc, rc)
    }
    case SWhile(_, cond, body) -> {
      collectCallKeys(cond, acc, rc)
      collectBlockKeys(body, acc, rc)
    }
    case SLoop(_, body) -> collectBlockKeys(body, acc, rc)
    case SInvariant(ex) -> collectCallKeys(ex, acc, rc)
    case SExpr(ex) -> collectCallKeys(ex, acc, rc)
    case SRule(lhs, rhs) -> {
      collectCallKeys(lhs, acc, rc)
      collectCallKeys(rhs, acc, rc)
    }
    case SItem(it) -> {
      match it.kind {
        case IFunc(decl) -> collectFnBodyKeys(decl, acc, rc)
        case _ -> {
        }
      }
    }
    case _ -> {
    }
  }
}

func collectBlockKeys(b: in Block, acc: in List[String], rc: in Map[String, String]): Unit {
  var i = 0
  while i < b.statements.count {
    collectStmtKeys(b.statements[i], acc, rc)
    i = i + 1
  }
}

func collectFnBodyKeys(decl: in FunctionDecl, acc: in List[String], rc: in Map[String, String]): Unit {
  // A default argument is evaluated at each call that omits it, so what it
  // calls is reachable whenever the function is.
  for p in decl.params {
    match p.dflt {
      case Some(d) -> collectCallKeys(d, acc, rc)
      case None -> {
      }
    }
  }
  // The typed IR checks a function's contract clauses in its body, so what a
  // clause calls is reachable whenever the function is.
  for clause in decl.contracts {
    match clause {
      case CCRequires(ex, _) -> collectCallKeys(ex, acc, rc)
      case CCEnsures(ex, _) -> collectCallKeys(ex, acc, rc)
      case CCWhen(ex, _) -> collectCallKeys(ex, acc, rc)
      case CCDecreases(_, _) -> ()
      case CCRaises(_, _) -> ()
    }
  }
  match decl.body {
    case Some(fb) -> {
      match fb {
        case FBExpr(ex) -> collectCallKeys(ex, acc, rc)
        case FBBlock(b) -> collectBlockKeys(b, acc, rc)
      }
    }
    case None -> {
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Runtime archive + clang discovery.
// ─────────────────────────────────────────────────────────────────────────────
func walkUpFor(start: in String, rel: in String): String {
  if start.length == 0 {
    return ""
  }
  var dir = start
  var hop = 0
  while hop < 32 {
    val candidate = Path.join(dir, rel)
    if File.fileExists(candidate) {
      return candidate
    }
    val parent = Path.dirname(dir)
    if parent.length == 0 or parent == dir {
      return ""
    }
    dir = parent
    hop = hop + 1
  }
  ""
}

/// Locate `lyric_rt.a` (D-N-009): `$LYRIC_RT_PATH` override, the
/// installed layout (`<bin>/lib/`, `<bin>/`), then the dev layout
/// (`lyric-rt/build/lyric_rt.a` walking up from the binary and the CWD).
pub func findLyricRtArchive(): String {
  val envOverride = Environment.getVarOrDefault("LYRIC_RT_PATH", "")
  if envOverride.length > 0 and File.fileExists(envOverride) {
    return envOverride
  }
  val appBase = Environment.appBaseDirectory()
  val installedLib = Path.join(Path.join(appBase, "lib"), "lyric_rt.a")
  if File.fileExists(installedLib) {
    return installedLib
  }
  val beside = Path.join(appBase, "lyric_rt.a")
  if File.fileExists(beside) {
    return beside
  }
  val devRel = Path.join(Path.join("lyric-rt", "build"), "lyric_rt.a")
  var hit = walkUpFor(appBase, devRel)
  if hit.length > 0 {
    return hit
  }
  walkUpFor(Environment.currentDirectory(), devRel)
}

/// The one Windows triple the native backend targets (docs/67 G9).
pub val windowsTriple = "x86_64-pc-windows-msvc"

/// Whether `triple` names a Windows target, of any architecture or ABI.
pub func isWindowsTriple(triple: in String): Bool {
  Str.contains(triple, "windows") or Str.contains(triple, "win32") or Str.contains(triple, "mingw")
}

/// Whether a native build for `triple` produces a Windows executable: the
/// triple names Windows, or it is empty (the host) and the host is Windows.
pub func nativeTargetIsWindows(triple: in String): Bool {
  if triple.length == 0 {
    Environment.isWindows()
  } else {
    isWindowsTriple(triple)
  }
}

/// The triple a self-test that codegens and links for the host passes to
/// `codegenNativePackage`: empty (the backend's default System V lowering,
/// which matches every POSIX host the suites run on) except on a Windows host,
/// whose Microsoft x64 ABI only `windowsTriple` selects.
pub func nativeHostCodegenTriple(): String {
  if Environment.isWindows() {
    windowsTriple
  } else {
    ""
  }
}

/// The path a native executable for `triple` is written to: `path` itself,
/// or with `.exe` appended for a Windows target when it has no `.exe` already,
/// since Windows starts a program only by its extension.
pub func nativeExecutablePath(path: in String, triple: in String): String {
  if nativeTargetIsWindows(triple) and not Str.endsWith(Str.toLower(path), ".exe") {
    path + ".exe"
  } else {
    path
  }
}

/// Locate the Windows `lyric_rt` archive: `$LYRIC_RT_WINDOWS_PATH`, then on a
/// Windows host `$LYRIC_RT_PATH`, the installed layout
/// (`<bin>/lib/lyric_rt-x86_64-pc-windows-msvc.lib`), then the dev layout
/// (`lyric-rt/build-x86_64-pc-windows-msvc/lyric_rt.lib`, from
/// `make -C lyric-rt windows`).
///
/// `dynamicCrt` selects the build against the DLL C runtime instead
/// (`$LYRIC_RT_WINDOWS_MD_PATH`, `lyric_rt_md-<triple>.lib`,
/// `lyric_rt_md.lib`), which AddressSanitizer needs: its Windows runtime
/// works only with the DLL C runtime, while ordinary programs link the static
/// one so they need no Visual C++ redistributable.
func findWindowsRtArchive(dynamicCrt: in Bool): String {
  val stem = if dynamicCrt { "lyric_rt_md" } else { "lyric_rt" }
  val winOverride = Environment.getVarOrDefault(
    if dynamicCrt { "LYRIC_RT_WINDOWS_MD_PATH" } else { "LYRIC_RT_WINDOWS_PATH" },
    ""
  )
  if winOverride.length > 0 and File.fileExists(winOverride) {
    return winOverride
  }
  if Environment.isWindows() and not dynamicCrt {
    val hostOverride = Environment.getVarOrDefault("LYRIC_RT_PATH", "")
    if hostOverride.length > 0 and File.fileExists(hostOverride) {
      return hostOverride
    }
  }
  val appBase = Environment.appBaseDirectory()
  val installed = Path.join(Path.join(appBase, "lib"), stem + "-" + windowsTriple + ".lib")
  if File.fileExists(installed) {
    return installed
  }
  val devRel = Path.join(Path.join("lyric-rt", "build-" + windowsTriple), stem + ".lib")
  val hit = walkUpFor(appBase, devRel)
  if hit.length > 0 {
    return hit
  }
  walkUpFor(Environment.currentDirectory(), devRel)
}

/// Whether the extra clang flags ask for AddressSanitizer.
func wantsAsan(flags: in List[String]): Bool {
  for f in flags {
    if f == "-fsanitize=address" {
      return true
    }
  }
  false
}

/// The AddressSanitizer runtime a Windows ASan build loads.
val windowsAsanDll: String = "clang_rt.asan_dynamic-x86_64.dll"

/// Where clang keeps `windowsAsanDll` for `triple`: what
/// `-print-file-name` finds on its library path, else the resource
/// directory's `lib/windows`; "" when neither has it.
func findWindowsAsanDll(triple: in String): String {
  val args: List[String] = newList()
  args.add("--target=" + triple)
  args.add("-print-file-name=" + windowsAsanDll)
  match Process.runCapture("clang", args, 60000) {
    case Ok(res) -> {
      val p = Str.trim(res.stdout)
      if res.exitCode == 0 and p != windowsAsanDll and File.fileExists(p) {
        return p
      }
    }
    case Err(_) -> ()
  }
  val rargs: List[String] = newList()
  rargs.add("--target=" + triple)
  rargs.add("-print-resource-dir")
  match Process.runCapture("clang", rargs, 60000) {
    case Ok(res) -> {
      val candidate = Path.join(Path.join(Path.join(Str.trim(res.stdout), "lib"), "windows"), windowsAsanDll)
      if res.exitCode == 0 and File.fileExists(candidate) {
        return candidate
      }
    }
    case Err(_) -> ()
  }
  ""
}

/// Copies `windowsAsanDll` beside the executable at `exePath`, where the
/// loader looks first.  Reports N0026 and returns false when clang has no
/// such runtime (an LLVM install without compiler-rt).
func bundleWindowsAsanDll(exePath: in String, triple: in String): Bool {
  val dll = findWindowsAsanDll(triple)
  if dll.length == 0 {
    Console.error(
      "error[N0026]: an AddressSanitizer build for Windows needs " + windowsAsanDll +
        ", which this clang does not have (install LLVM with compiler-rt, as the official Windows installer does)"
    )
    return false
  }
  val dest = Path.join(Path.dirname(exePath), windowsAsanDll)
  match File.readBytes(dll) {
    case Ok(bytes) -> match File.writeBytes(dest, bytes) {
      case Ok(_) -> true
      case Err(e) -> {
        Console.error("error[N0026]: cannot copy " + dll + " to " + dest + ": " + IOError.message(e))
        false
      }
    }
    case Err(e) -> {
      Console.error("error[N0026]: cannot read " + dll + ": " + IOError.message(e))
      false
    }
  }
}

/// The system's temporary directory: `$TMPDIR`, `$TEMP`, `$TMP`, then
/// `/tmp` (the same chain the self-tests use).
pub func nativeTempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

/// A test program's exit status as a POSIX host reports it: the low byte of
/// what `main` returned.  Windows passes the full 32-bit value through, so the
/// native self-tests compare this to keep one expected value on every host.  A
/// negative Windows code (an NTSTATUS failure such as an access violation) is
/// returned unchanged, so a crash never reads as a small status; a test whose
/// `main` returns a negative value would therefore read differently by host.
pub func nativeExitStatus(code: in Int): Int {
  if code < 0 {
    code
  } else {
    code % 256
  }
}

/// A scratch directory `name` under `nativeTempBase()`, created when
/// missing.  The native self-tests write their binaries here.
pub func nativeScratchDir(name: in String): String {
  val dir = Path.join(nativeTempBase(), name)
  val _ = File.createDir(dir)
  dir
}

/// Links the LLVM IR at `llPath` with lyric-rt into a host executable at
/// `outputPath` (with `.exe` on Windows), exactly as a host `lyric build
/// --target native` links: the host's runtime archive and system
/// libraries, `-fsanitize=address` when `sanitize` (with the DLL C runtime
/// and its ASan DLL beside the program on Windows), then `extraArgs` (extra
/// objects or `-l` libraries).  Returns the executable's path, or clang's
/// error output.
pub func linkNativeIr(
  llPath: in String, outputPath: in String, sanitize: in Bool, extraArgs: in List[String]
): Result[String, String] {
  val isWindows = Environment.isWindows()
  val rt = if isWindows { findWindowsRtArchive(sanitize) } else { findLyricRtArchive() }
  if rt.length == 0 {
    return Err(
      error = "the lyric_rt archive was not found (build it with `make -C lyric-rt`" +
        (if isWindows { " windows" } else { "" }) +
        ")"
    )
  }
  val exe = nativeExecutablePath(outputPath, "")
  val args: List[String] = newList()
  args.add("-O0")
  if sanitize {
    args.add("-fsanitize=address")
  }
  if isWindows {
    args.add("--target=" + windowsTriple)
    args.add("-fuse-ld=lld")
    if sanitize {
      // clang's MSVC link step picks the DLL-CRT AddressSanitizer thunk only
      // when `_DLL` is defined (as `/MD` does); `-fms-runtime-lib` alone gets
      // the static-CRT thunk, whose malloc clashes with ucrt.lib's.
      args.add("-fms-runtime-lib=dll")
      args.add("-D_DLL")
    }
  }
  args.add(llPath)
  for a in extraArgs {
    args.add(a)
  }
  args.add(rt)
  if isWindows {
    for lib in windowsSystemLibs() {
      args.add(lib)
    }
  } else {
    args.add("-lm")
    args.add("-lpthread")
    args.add("-ldl")
  }
  args.add("-o")
  args.add(exe)
  match Process.runCapture("clang", args, 300000) {
    case Ok(res) -> {
      if res.exitCode != 0 {
        return Err(error = "clang failed on " + llPath + ": " + res.stderr)
      }
    }
    case Err(e) -> return Err(error = "clang could not be started: " + e)
  }
  if isWindows and sanitize and not bundleWindowsAsanDll(exe, windowsTriple) {
    return Err(error = "the AddressSanitizer runtime could not be bundled (see stderr)")
  }
  Ok(value = exe)
}

/// The system import libraries every Windows link names, all used by the
/// runtime (lyric-rt's `WIN_LIBS`): CNG entropy (`bcrypt`), the UTF-16
/// command-line parser (`shell32`), the security descriptors of the
/// child-process pipes (`advapi32`), Winsock (`ws2_32`), and Schannel with the
/// certificate and key APIs (`secur32`, `crypt32`, `ncrypt`).
func windowsSystemLibs(): List[String] {
  val libs: List[String] = newList()
  for name in ["bcrypt", "shell32", "advapi32", "ws2_32", "secur32", "crypt32", "ncrypt"] {
    libs.add("-l" + name)
  }
  libs
}

/// Whether `triple` targets WebAssembly (docs/35): those builds link with a
/// wasi-sdk clang against the per-triple `lyric_rt` archive, never the host's.
func isWasmTriple(triple: in String): Bool {
  Str.startsWith(triple, "wasm32")
}

/// clang's canonical spelling of the WASI triple. `wasm32-wasi` is WASI
/// preview 1, which clang 23 (wasi-sdk 34) deprecates under that name and whose
/// sysroot only carries headers as `wasm32-wasip1`; the short form also makes
/// clang print an "overriding the module target triple" warning.
pub func normalizeNativeTriple(triple: in String): String {
  if triple == "wasm32-wasi" {
    return "wasm32-unknown-wasip1"
  }
  if isWindowsMsvcX64(triple) {
    return windowsTriple
  }
  triple
}

/// The directory name of the prebuilt standard library for `triple`: the architecture, operating system and C
/// library, without the spellings that differ between hosts of one platform (the Linux vendor, the macOS version and
/// `darwin`/`macosx`), so that a set built on one machine is found on another (docs/76 §12.3).
pub func nativeStdlibTriple(triple: in String): String {
  val t = normalizeNativeTriple(triple)
  // Every wasm32 spelling is the one WASI target (`wasm32-wasi`, `wasm32-unknown-wasip1`).
  if Str.startsWith(t, "wasm32") {
    return "wasm32-wasip1"
  }
  val parts = Str.split(t, "-")
  if parts.length >= 3 and parts[1] == "apple" and (Str.startsWith(parts[2], "darwin") or Str.startsWith(parts[2], "macos")) {
    return (if parts[0] == "aarch64" { "arm64" } else { parts[0] }) + "-apple-darwin"
  }
  if parts.length >= 3 and parts[parts.length - 2] == "linux" and parts[parts.length - 1] == "gnu" {
    return parts[0] + "-unknown-linux-gnu"
  }
  t
}

/// The triple a satellite package of a build for this host is named for (docs/76 §2.1): without the OS version or the
/// Linux vendor, and `aarch64` for Apple's `arm64`.
pub func hostSatelliteTriple(): String {
  satelliteTripleFor(detectHostTriple())
}

/// The triple a satellite package of a build for `triple` is named for.
pub func satelliteTripleFor(triple: in String): String {
  if isWasmTriple(triple) {
    return "wasm32-wasip1"
  }
  val t = nativeStdlibTriple(triple)
  if Str.startsWith(t, "arm64-apple-") {
    "aarch64" + Str.substring(t, 5)
  } else {
    t
  }
}

/// The operating system `@cfg(target_os = "X")` tests for a build for
/// `triple` (the host's when empty): `linux`, `macos`, `windows` or `wasi`,
/// or "" for a triple naming none of them.
pub func nativeTargetOs(triple: in String): String {
  val t = if triple.length > 0 { triple } else { detectHostTriple() }
  if isWasmTriple(t) or Str.contains(t, "wasi") {
    "wasi"
  } else if isWindowsTriple(t) {
    "windows"
  } else if Str.contains(t, "apple") or Str.contains(t, "darwin") or Str.contains(t, "macos") {
    "macos"
  } else if Str.contains(t, "linux") {
    "linux"
  } else {
    ""
  }
}

/// Whether `triple` is Windows x86-64 with the MSVC environment under any
/// vendor or version spelling: `clang -print-effective-triple` on a Windows
/// host prints the MSVC version (`x86_64-pc-windows-msvc19.40.33811`), and
/// `x86_64-unknown-windows-msvc` names the same target.
func isWindowsMsvcX64(triple: in String): Bool {
  val parts = Str.split(triple, "-")
  parts.length == 4 and (parts[0] == "x86_64" or parts[0] == "amd64") and parts[2] == "windows" and
    Str.startsWith(parts[3], "msvc")
}

/// Locate the wasm32 `lyric_rt` archive: `$LYRIC_RT_WASM32_PATH` override, the
/// installed layout (`<bin>/lib/lyric_rt-wasm32-wasi.a`), then the dev layout
/// (`lyric-rt/build-wasm32-wasi/lyric_rt.a`).  `$LYRIC_RT_PATH` is the HOST
/// archive's override and never applies here.
func findWasmRtArchive(): String {
  val envOverride = Environment.getVarOrDefault("LYRIC_RT_WASM32_PATH", "")
  if envOverride.length > 0 and File.fileExists(envOverride) {
    return envOverride
  }
  val appBase = Environment.appBaseDirectory()
  val installed = Path.join(Path.join(appBase, "lib"), "lyric_rt-wasm32-wasi.a")
  if File.fileExists(installed) {
    return installed
  }
  val devRel = Path.join(Path.join("lyric-rt", "build-wasm32-wasi"), "lyric_rt.a")
  val hit = walkUpFor(appBase, devRel)
  if hit.length > 0 {
    return hit
  }
  walkUpFor(Environment.currentDirectory(), devRel)
}

/// The wasi-sdk install root (`$WASI_SDK_PATH`, the variable wasi-sdk's own
/// docs use), or "" when it is not set or has no clang.
func findWasiSdk(): String {
  val root = Environment.getVarOrDefault("WASI_SDK_PATH", "")
  if root.length > 0 and File.fileExists(Path.join(Path.join(root, "bin"), "clang")) {
    return root
  }
  ""
}

/// The host triple from `clang -print-effective-triple`, or "" when
/// clang is unavailable.
func detectHostTriple(): String {
  val args: List[String] = newList()
  args.add("-print-effective-triple")
  match Process.runCapture("clang", args, 30000) {
    case Ok(res) -> {
      if res.exitCode == 0 {
        Str.trim(res.stdout)
      } else {
        ""
      }
    }
    case Err(_) -> ""
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.9. The bundled stdlib.  Native compiles the `Std.*` packages from source
// into every binary (there is no precompiled stdlib to link against), so each
// build parses them, and type-checks the ones its import closure reaches.
// ─────────────────────────────────────────────────────────────────────────────
/// One stdlib source file of a native build (`Lyric.Emitter.findStdlibSourcesNative`):
/// its text, and the path a diagnostic in it names.
pub record NativeStdlibFile {
  path: String
  source: String
}

/// The parsed stdlib: every package's cross-package surface for the type
/// check, and each package's whole file and source path for bundling.
record NativeStdlib {
  importedPkgs: List[ImportedPackage]
  byPkg: Map[String, SourceFile]
  pathByPkg: Map[String, String]
  /// Per package, the hash of the source of every file declaring it, the key
  /// material of the check cache (`Lyric.NativeStdlibCache`, #7971).
  hashByPkg: Map[String, String]
  /// Where check-cache entries live ("" = cache off), the compiler fingerprint
  /// ("" = unknown, so off) and the target the checker saw.
  cacheDir: String
  compilerId: String
  cacheTarget: String
  /// Per package, the error diagnostics of parsing its files, reported when the package is bundled (#10190): the
  /// binary is built from this source, so a parse error in it must stop the build as it does on the JVM.
  parseErrorsByPkg: Map[String, List[Diagnostic]] = newMap()
}

func parseNativeStdlib(stdlibFiles: in List[NativeStdlibFile], targetOs: in String): NativeStdlib {
  val noFeatures: List[String] = newList()
  val nativeFeatures = Cfg.withTargetOsFeature(Cfg.withTargetFeature(noFeatures, "native"), targetOs)
  val importedPkgs: List[ImportedPackage] = newList()
  val byPkg: Map[String, SourceFile] = newMap()
  val pathByPkg: Map[String, String] = newMap()
  val hashByPkg: Map[String, String] = newMap()
  val parseErrorsByPkg: Map[String, List[Diagnostic]] = newMap()
  for sf in stdlibFiles {
    val pr = parse(sf.source)
    // A parse error of a stdlib package is reported when the package is bundled (`checkBundledStdlibPackage`), not
    // here: the packages a build does not reach cannot block it.
    val stdCfg = Cfg.applyCfgErasure(nativeFeatures, noFeatures, pr.file)
    // With invariant construction checkers (#7222) the caller-side entry points (docs/70 §10.2), as the other packages
    // of a build have them.
    val entryOrigins: Map[String, Span] = newMap()
    val stdFile = expandEntries(synthesizeInvariantCheckers(Resolve.canonicalSignatureTypes(stdCfg.file)), entryOrigins)
    val pkgItems: List[Item] = newList()
    for it in stdFile.items {
      if pipeIsCrossPackageItemProject(it) {
        pkgItems.add(it)
      }
    }
    val pn = dottedPath(stdFile.packageDecl.path)
    for pd in pr.diagnostics {
      if pd.severity == DiagError {
        match mapGet(parseErrorsByPkg, pn) {
          case Some(known) -> known.add(pd)
          case None -> {
            val fresh: List[Diagnostic] = newList()
            fresh.add(pd)
            parseErrorsByPkg.add(pn, fresh)
          }
        }
      }
    }
    importedPkgs.add(
      ImportedPackage(
        name = pn,
        stdlib = true,
        items = pkgItems,
        imports = collectImportNames(stdFile.imports),
        wholeImports = collectWholeImportNames(stdFile.imports),
        importDecls = stdFile.imports,
        reexports = collectReexportNames(stdFile.imports)
      )
    )
    if pn.length > 0 and not byPkg.containsKey(pn) {
      byPkg.add(pn, stdFile)
      pathByPkg.add(pn, sf.path)
    }
    val fileHash = NativeStdlibCache.sourceHash(sf.source)
    match mapGet(hashByPkg, pn) {
      case Some(known) -> hashByPkg.add(pn, known + fileHash)
      case None -> hashByPkg.add(pn, fileHash)
    }
  }
  val cacheDir = NativeStdlibCache.cacheDir()
  val compilerId = if cacheDir.length > 0 {
    NativeStdlibCache.compilerFingerprint(Environment.appBaseDirectory())
  } else {
    ""
  }
  NativeStdlib(
    importedPkgs = importedPkgs,
    byPkg = byPkg,
    pathByPkg = pathByPkg,
    hashByPkg = hashByPkg,
    cacheDir = cacheDir,
    compilerId = compilerId,
    cacheTarget = "native:" + targetOs,
    parseErrorsByPkg = parseErrorsByPkg
  )
}

/// Type-check bundled stdlib package `pkg` (#7933), the counterpart of the
/// user package's fatal check (#7910): the native binary is built from this
/// source, so an ill-typed kernel or stdlib body must stop the build like
/// an ill-typed package of the program does.  Only error-severity
/// diagnostics are reported, labelled with the stdlib file's path; a
/// stdlib warning is not the user's to act on.  The package is checked
/// against the packages its own import closure reaches rather than the
/// whole stdlib, which bounds the signature resolution each check repeats.
/// Returns None after reporting an error, else the package as parsed: its
/// bodies are lowered from the typed IR.
func checkBundledStdlibPackage(pkg: in String, file: in SourceFile, stdlib: in NativeStdlib): Option[SourceFile] {
  match mapGet(stdlib.parseErrorsByPkg, pkg) {
    case Some(parseErrors) -> {
      val _ = DiagUtil.diagReportAndAbortInPkg(stdlibDiagLabel(pkg, stdlib), parseErrors)
      return None
    }
    case None -> ()
  }
  val visible = stdlibImportClosure(pkg, stdlib)
  val key = stdlibCheckCacheKey(pkg, visible, stdlib)
  if NativeStdlibCache.lookup(stdlib.cacheDir, key) {
    traceStdlibCheckCache("hit", pkg)
    return Some(value = file)
  }
  val tcRes = checkWithImportedPackagesForNative(file, visible)
  val errors: List[Diagnostic] = newList()
  for d in tcRes.diagnostics {
    if d.severity == DiagError {
      errors.add(d)
    }
  }
  if errors.count == 0 {
    val stored = NativeStdlibCache.store(stdlib.cacheDir, key)
    traceStdlibCheckCache(if stored { "miss-stored" } else { "miss" }, pkg)
    return Some(value = file)
  }
  DiagUtil.diagReportAndAbortInPkg(stdlibDiagLabel(pkg, stdlib), errors)
  None
}

/// The check-cache key of `pkg` checked against `visible` (its import
/// closure, in load order); "" when the cache is off.  Covers every input the
/// check reads: see `Lyric.NativeStdlibCache`.
func stdlibCheckCacheKey(pkg: in String, visible: in List[ImportedPackage], stdlib: in NativeStdlib): String {
  if stdlib.cacheDir.length == 0 {
    return ""
  }
  val parts: List[NativeStdlibCache.KeyPart] = newList()
  parts.add(NativeStdlibCache.KeyPart(name = pkg, sourceHash = stdlibPkgHash(stdlib, pkg)))
  for ip in visible {
    parts.add(NativeStdlibCache.KeyPart(name = ip.name, sourceHash = stdlibPkgHash(stdlib, ip.name)))
  }
  NativeStdlibCache.entryKey(stdlib.compilerId, stdlib.cacheTarget, pkg, parts)
}

func stdlibPkgHash(stdlib: in NativeStdlib, pkg: in String): String {
  match mapGet(stdlib.hashByPkg, pkg) {
    case Some(h) -> h
    case None -> ""
  }
}

/// `LYRIC_TRACE_STDLIB_CHECK_CACHE=1` reports each package's cache outcome on
/// stderr (`hit`, `miss`, `miss-stored`), for diagnosing build
/// time and for the cache's tests.
func traceStdlibCheckCache(outcome: in String, pkg: in String) {
  if Environment.getVarOrDefault("LYRIC_TRACE_STDLIB_CHECK_CACHE", "") == "1" {
    Console.error("stdlib-check-cache: " + outcome + " " + pkg)
  }
}

/// True when an import of `pkg` should have been satisfied by the bundled
/// stdlib: the `Std` head is reserved for it.
func isStdlibPackageName(pkg: in String): Bool {
  pkg == "Std" or Str.startsWith(pkg, "Std.")
}

/// The diagnostic for a `Std.*` import the bundled stdlib cannot satisfy
/// (#8455).  With no stdlib package loaded at all (`loadedPackages == 0`) the
/// search itself failed (`N0029`: the message names every location
/// `Lyric.Emitter.findStdlibSourcesNative` looks in, with `stdPathOverride`
/// the value of `LYRIC_STD_PATH`); with some loaded, the package is simply
/// absent from them (`N0030`).  Either way the build stops before codegen
/// would surface it as an unrelated `N0007` unresolved call.
pub func missingStdlibMessage(pkg: in String, loadedPackages: in Int, stdPathOverride: in String): String {
  if loadedPackages == 0 {
    val overrideDesc = if stdPathOverride.length == 0 { "unset" } else { "'" + stdPathOverride + "'" }
    "error[N0029]: no standard library sources were found for --target native (needed by the import of '" + pkg +
      "'). Searched, in order: $LYRIC_STD_PATH (" +
      overrideDesc +
      "); lyric-stdlib/std in the directory of the lyric binary and each of its parents; lyric-stdlib/std in the current directory and each of its parents. Set LYRIC_STD_PATH to the lyric-stdlib/std directory of a Lyric checkout or install, or run lyric from inside one."
  } else {
    "error[N0030]: package '" + pkg +
      "' is imported, but no file of the standard library that was found declares it. Check that LYRIC_STD_PATH (or the lyric-stdlib/std next to the lyric binary) points at a stdlib that matches this compiler, and that '" +
      pkg +
      "' is spelled correctly."
  }
}

func reportMissingStdlibPackage(pkg: in String, stdlib: in NativeStdlib) {
  Console.error(missingStdlibMessage(pkg, stdlib.importedPkgs.count, Environment.getVarOrDefault("LYRIC_STD_PATH", "")))
}

/// The label a diagnostic in bundled stdlib package `pkg` is reported
/// under: its source file's path, or the package name when it has none.
func stdlibDiagLabel(pkg: in String, stdlib: in NativeStdlib): String {
  match mapGet(stdlib.pathByPkg, pkg) {
    case Some(p) -> if p.length > 0 { p } else { pkg }
    case None -> pkg
  }
}

/// Record decls of every package visible to bundled stdlib package `pkg`
/// (#7212): threaded into the `?`-hoist so an `impl` block's target type
/// resolves its own fields when it is declared in another bundled package,
/// as `pipeCheckAndMono` does for the entry file with `monoRecordDecls`.
func stdlibVisibleRecordDecls(pkg: in String, stdlib: in NativeStdlib): List[RecordDecl] {
  pipeRecordDecls(flattenImportedItems(stdlibImportClosure(pkg, stdlib)))
}

/// The stdlib packages `pkg` reaches through its imports, transitively,
/// itself excluded: the scope a check of `pkg`'s own source needs.  Kept in
/// stdlib load order, which the checker's last-registered-wins lookup
/// depends on (kernels before the public files that re-export them; see
/// `Lyric.Emitter.findStdlibSources`).
func stdlibImportClosure(pkg: in String, stdlib: in NativeStdlib): List[ImportedPackage] {
  // A package split across several files reaches the union of their imports.
  val importsOf: Map[String, List[String]] = newMap()
  for ip in stdlib.importedPkgs {
    match mapGet(importsOf, ip.name) {
      case Some(known) -> {
        for m in ip.imports {
          known.add(m)
        }
      }
      case None -> {
        val own: List[String] = newList()
        for m in ip.imports {
          own.add(m)
        }
        importsOf.add(ip.name, own)
      }
    }
  }
  val reached: Map[String, Bool] = newMap()
  val worklist: List[String] = newList()
  worklist.add(pkg)
  var wi = 0
  while wi < worklist.count {
    val n = worklist[wi]
    wi = wi + 1
    if not reached.containsKey(n) {
      reached.add(n, true)
      match mapGet(importsOf, n) {
        case Some(ns) -> {
          for m in ns {
            worklist.add(m)
          }
        }
        case None -> ()
      }
    }
  }
  val visible: List[ImportedPackage] = newList()
  for ip in stdlib.importedPkgs {
    if ip.name != pkg and reached.containsKey(ip.name) {
      visible.add(ip)
    }
  }
  visible
}

// `{ val v: T = init; v }`: the declared type sits on a typed local so the
// monomorphiser infers a generic initializer's type arguments from it
// (it reads annotated locals, not the function's return type).
func typedInitBlock(ty: in TypeExpr, init: in Expr, sp: in Span): Block {
  val name = "__lyric_mvinit_value"
  val noInner: Option[Pattern] = None
  val stmts: List[Statement] = newList()
  stmts.add(
    Statement(
      kind = SLocal(
        binding = LBVal(
          pat = Pattern(kind = PBinding(name = name, inner = noInner), span = sp),
          ty = Some(value = ty),
          init = init
        )
      ),
      span = sp
    )
  )
  val segs: List[String] = newList()
  segs.add(name)
  stmts.add(
    Statement(
      kind = SExpr(expr = Expr(kind = EPath(path = ModulePath(segments = segs, span = sp)), span = sp)),
      span = sp
    )
  )
  Block(statements = stmts, span = sp)
}

/// Adds each specialisation of a value-generic record that one package
/// made of another package's record to the declaring package's file, once
/// (D173 item 3): every package then names the one `Pkg.Vec__V3`, and the
/// declaring package keeps its own specialisation when it made one itself.
func withForeignValueRecords(files: in List[SourceFile], records: in List[ForeignValueRecord]): Unit {
  if records.count == 0 {
    return
  }
  var fi = 0
  while fi < files.count {
    val f = files[fi]
    val pkg = dottedPath(f.packageDecl.path)
    val present: Map[String, Bool] = newMap()
    for it in f.items {
      val name = recordItemName(it)
      if name.length > 0 and not present.containsKey(name) {
        present.add(name, true)
      }
    }
    val added: List[Item] = newList()
    for fr in records {
      val name = recordItemName(fr.item)
      if fr.pkg == pkg and name.length > 0 and not present.containsKey(name) {
        present.add(name, true)
        added.add(fr.item)
      }
    }
    if added.count > 0 {
      val items: List[Item] = newList()
      for it in f.items {
        items.add(it)
      }
      for it in added {
        items.add(it)
      }
      files[fi] = f.copy(items = items)
    }
    fi = fi + 1
  }
}

func recordItemName(it: in Item): String {
  match it.kind {
    case IRecord(d) -> d.name
    case IExposedRec(d) -> d.name
    case IOpaque(d) -> d.name
    case IUnion(d) -> d.name
    case _ -> ""
  }
}

/// `file` with `generics` (visible generic functions, as they stood before
/// monomorphisation) appended, for codegen's own instantiation at a
/// cross-package call.
func withGenericItems(file: in SourceFile, generics: in List[Item]): SourceFile {
  if generics.count == 0 {
    return file
  }
  val items: List[Item] = newList()
  for it in file.items {
    items.add(it)
  }
  for g in generics {
    items.add(g)
  }
  file.copy(items = items)
}

// Native stores a module-level `val` with a non-literal initializer in a static
// global that start-up code fills in (`Lyric.LlvmCodegen.loadModuleGlobal`).
// That initializer becomes a function, appended here BEFORE type check and
// monomorphisation so a generic initializer (`val m: Map[Int, V] = newMap()`)
// is checked and instantiated like any call. Only a `val` with a declared type
// is hoisted (the function needs a return type); the `val` itself stays so
// name resolution and the type check are unchanged.
func hoistModuleValInits(sf: in SourceFile, only: in Option[Map[String, Bool]] = None): SourceFile {
  val items: List[Item] = newList()
  val hoisted: List[Item] = newList()
  for it in sf.items {
    match it.kind {
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(vn, _) -> {
            match decl.ty {
              case Some(ty) -> {
                if not isLiteralInit(decl.init) and (match only { case Some(names) -> names.containsKey(vn); case None -> true }) {
                  hoisted.add(mvInitFuncItem(vn, ty, decl.init, decl.span))
                  // The `val` now just calls its initializer function, so the
                  // (possibly generic) initializer expression lives only in
                  // the typed hoisted body.
                  val newDecl = ValDecl(pattern = decl.pattern, ty = decl.ty, init = mvInitCallExpr(vn, decl.span), span = decl.span)
                  items.add(
                    Item(
                      docComments = it.docComments,
                      annotations = it.annotations,
                      visibility = it.visibility,
                      kind = IVal(decl = newDecl),
                      span = it.span
                    )
                  )
                } else {
                  items.add(it)
                }
              }
              case None -> items.add(it)
            }
          }
          case _ -> items.add(it)
        }
      }
      case _ -> items.add(it)
    }
  }
  for h in hoisted {
    items.add(h)
  }
  sf.copy(items = items)
}

/// `file` with each module value that has a computed initialiser and no declared type typed as the check types it, and its
/// initialiser hoisted like a declared one (D1726): hoisting runs before the check, so those values need a check of their
/// own.  Its diagnostics are dropped: the build checks the file again and reports them.
func hoistInferredValInits(file: in SourceFile, importedPkgs: in List[ImportedPackage], label: in String): SourceFile {
  val untyped: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IVal(decl) -> match decl.pattern.kind {
        case PBinding(vn, _) -> if isNone(decl.ty) and not isLiteralInit(decl.init) {
          untyped[vn] = true
        }
        case _ -> ()
      }
      case _ -> ()
    }
  }
  if untyped.count == 0 {
    return file
  }
  val noFiles: List[String] = newList()
  val opts = nativeMiddleEndOptions(label, noFiles, newList(), newMap(), newList(), newList(), "", true)
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  match pipeCheckFront(file, importedPkgs, opts, collectDiagnostics(located)) {
    case Some(front) -> hoistModuleValInits(
      annotateModuleVals(file, front.tcRes.symbols.moduleValTypes),
      Some(value = untyped)
    )
    case None -> file
  }
}

/// Add to `reachable` and `worklist` the initialiser function of each non-literal module value of `f`.
func seedModuleValInits(f: in SourceFile, reachable: in Map[String, Bool], worklist: in List[String]): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  for item in f.items {
    match item.kind {
      case IFunc(decl) -> if Str.startsWith(decl.name, mvInitFnName("")) {
        val id = pkg + "." + decl.name + "/0"
        if not reachable.containsKey(id) {
          reachable.add(id, true)
          worklist.add(id)
        }
      }
      case _ -> ()
    }
  }
}

/// The function computing module-level `val` `vn`'s initial value: `init`
/// evaluated at the declared type `ty` (`Lyric.LlvmCodegen.mvInitFnName`).
func mvInitFuncItem(vn: in String, ty: in TypeExpr, init: in Expr, sp: in Span): Item {
  val noDocs: List[DocComment] = newList()
  val noAnns: List[Annotation] = newList()
  val noParams: List[Param] = newList()
  val noContracts: List[ContractClause] = newList()
  val fd = FunctionDecl(
    docComments = noDocs,
    annotations = noAnns,
    visibility = None,
    isAsync = false,
    name = mvInitFnName(vn),
    generics = None,
    params = noParams,
    ret = Some(value = ty),
    whereClause = None,
    contracts = noContracts,
    body = Some(value = FBBlock(block = typedInitBlock(ty, init, sp))),
    span = sp
  )
  Item(docComments = noDocs, annotations = noAnns, visibility = None, kind = IFunc(decl = fd), span = sp)
}

/// The call of `vn`'s initializer function, which the hoisted `val` holds.
func mvInitCallExpr(vn: in String, sp: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(mvInitFnName(vn))
  val noArgs: List[CallArg] = newList()
  val callee = Expr(kind = EPath(path = ModulePath(segments = segs, span = sp)), span = sp)
  Expr(kind = ECall(fn = callee, args = noArgs), span = sp)
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Public entry point.
// ─────────────────────────────────────────────────────────────────────────────
/// Compile `source` to a native executable at `outputPath`.
///
/// `stdlibFiles` are the stdlib source files (native-kernel variant — see
/// `Lyric.Emitter.findStdlibSourcesNative`).  `triple` ""
/// means "the host triple per clang"; `optLevel` "" defaults to "2".
/// Returns true when the binary was produced.
pub func compileToNative(
  source: in String,
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
): Bool {
  val noFlags: List[String] = newList()
  val noDefines: List[String] = newList()
  compileToNativeWithFlags(source, outputPath, stdlibFiles, triple, optLevel, noFlags, noDefines, "", true)
}

/// `file` with each `config` field whose type is a type alias retyped as the
/// aliased type.  The reader `hoistConfigReaders` writes for a field, and the
/// checker's G0009 rule, go by the type's written name, so an alias has to be
/// spelled out before both; `projectFiles` supplies the `pub` aliases of the
/// project packages `file` imports.
func resolveConfigFieldAliasesNative(file: in SourceFile, projectFiles: in List[SourceFile]): SourceFile {
  val own = modulePathJoin(file.packageDecl.path.segments)
  val deps: List[Resolve.DepPackage] = newList()
  for other in projectFiles {
    val name = modulePathJoin(other.packageDecl.path.segments)
    if name != own {
      deps.add(
        Resolve.DepPackage(
          name = name,
          items = other.items,
          reexports = Resolve.reexportsOf(other.imports),
          imports = other.imports
        )
      )
    }
  }
  Resolve.expandConfigFieldAliases(file, deps)
}

/// `compileToNative` with extra clang driver flags (e.g.
/// `-fsanitize=address` for the sanitizer-checked self-tests).
///
/// `path`, when non-empty, is `source`'s on-disk path (#6611): threaded
/// into `pipeParseAndErase` so parse-phase diagnostics name the real file
/// instead of unlabelled bare `gate("", …)` output — matching the MSIL and
/// JVM bridges' single-file diagnostics attribution (docs/63 §9.7 /
/// #6282/#6284). "" keeps the previous unlabelled behaviour.
pub func compileToNativeWithFlags(
  source: in String,
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  path: in String,
  contractsEnabled: in Bool = true,
): Bool {
  compileToNativeWithShape(
    source,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    path,
    contractsEnabled,
    ""
  )
}

/// The parsed shape argument: `module`, `component`, or "" plus the options a
/// `[wasm]` manifest table adds (`component;version=1.2.0;world=w;stack=131072`).
/// An option the build does not use is ignored.
record ShapeSpec {
  base: String
  version: String
  world: String
  stack: Int
  /// `wit=<path>`: where the generated WIT is written ("" = beside the component).
  witOut: String
  /// `js`: also transpile the component with `jco` into `<stem>-js/`.
  jsBindings: Bool
}

func parseShapeSpec(spec: in String): ShapeSpec {
  val parts = Str.split(spec, ";")
  var version = ""
  var world = ""
  var stack = 0
  var witOut = ""
  var jsBindings = false
  var i = 1
  while i < parts.length {
    val part = parts[i]
    val eq = Str.indexOfRaw(part, "=")
    if eq < 0 {
      if part == "js" {
        jsBindings = true
      }
    } else {
      val key = Str.substring(part, 0, eq)
      val value = Str.substring(part, eq + 1)
      if key == "version" {
        version = value
      } else if key == "world" {
        world = value
      } else if key == "stack" {
        stack = match Parse.parseOptInt(value) { case Some(n) -> n; case None -> 0 }
      } else if key == "wit" {
        witOut = value
      }
    }
    i = i + 1
  }
  val base = if parts.length > 0 { parts[0] } else { "" }
  ShapeSpec(base = base, version = version, world = world, stack = stack, witOut = witOut, jsBindings = jsBindings)
}

func shapeStackSize(spec: in ShapeSpec): String {
  if spec.stack > 0 {
    spec.stack.toString()
  } else {
    "1048576"
  }
}

func isWasmShape(shape: in String): Bool {
  val base = parseShapeSpec(shape).base
  base == "module" or base == "component"
}

/// For `--shape component`: append the generated canonical-ABI shims to the
/// package's AST and record its exports in `pkgs`; any other shape passes the
/// file through.  Reports the shims' `W0040` notes and an internal failure.
func shimForComponent(
  file: in SourceFile,
  shape: in String,
  pkgs: in List[ComponentPkg],
  peers: in List[SourceFile],
  sink: in DiagSink,
): Option[SourceFile] {
  if parseShapeSpec(shape).base != "component" {
    return Some(value = file)
  }
  val r = componentRewriteFile(file, peers)
  // The notes are warnings about what the component leaves out, which a
  // check has no use for.
  if not sink.collect {
    for n in r.info.notes {
      Console.error(n)
    }
  }
  if r.error.length > 0 {
    val msg = "component shim generation failed for package " + r.info.pkg + ": " + r.error
    if sink.collect {
      sink.located.add(DiagUtil.LocatedDiagnostic(path = r.info.pkg, diagnostic = errorDiagnostic("N0018", msg, file.span)))
    } else {
      Console.error("error[N0018]: " + msg)
    }
    return None
  }
  pkgs.add(r.info)
  Some(value = r.file)
}

/// For `--shape component`, expand a `@plugin` package (and the API packages
/// it uses) into component exports and host imports before the shims are
/// generated, so the shims carry them (docs/69 §9.3); any other shape passes
/// the file through.  `plugins` holds every source package of the build.
func pluginExpandForComponent(
  file: in SourceFile,
  shape: in String,
  plugins: in Map[String, PluginExpand.PluginPackage],
  label: in String,
  files: in List[String],
  sink: in DiagSink,
): Option[SourceFile] {
  if parseShapeSpec(shape).base != "component" {
    return Some(value = file)
  }
  pipePluginExpandForComponentTo(sink, file, plugins, label, files)
}

/// `compileToNativeWithFlags` with the output shape: "" for an ordinary native
/// binary, "module" for the wasm32 browser/JS-host module plus JS glue
/// (docs/35 W3).
pub func compileToNativeWithShape(
  source: in String,
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  path: in String,
  contractsEnabled: in Bool,
  shape: in String,
): Bool {
  val noFeatures: List[String] = newList()
  compileToNativeWithFeatures(
    source,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    path,
    contractsEnabled,
    shape,
    noFeatures,
    noFeatures
  )
}

/// `compileToNativeWithShape` for a single file built under a manifest's
/// `[features]` (D182): its `@cfg` items are erased with the active features
/// `activeFeatures` and the manifest-declared `declaredFeatures`, as a
/// `--target dotnet` or `--target jvm` build of the file erases them.
pub func compileToNativeWithFeatures(
  source: in String,
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  path: in String,
  contractsEnabled: in Bool,
  shape: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
): Bool {
  val clangFlags: List[String] = newList()
  for f in extraClangFlags {
    clangFlags.add(f)
  }
  if ltoRequested() {
    if shape.length > 0 {
      Console.error(ltoShapeError)
      return false
    }
    clangFlags.add("-flto=thin")
    // wasi-sdk's clang already links with wasm-ld, which reads the bitcode.
    if not isWasmTriple(normalizeNativeTriple(triple)) and nativeTargetOs(triple) != "macos" {
      clangFlags.add("-fuse-ld=lld")
    }
  }
  // The prebuilt standard library is consumed by the project path: a single source is a project of one package.
  if nativeStdlibDirFor(triple, shape).length > 0 {
    val sources: List[String] = newList()
    sources.add(source)
    val paths: List[String] = newList()
    if path.length > 0 {
      paths.add(path)
    }
    val packages: List[NativeSourcePackage] = newList()
    packages.add(
      NativeSourcePackage(name = dottedPath(parse(source).file.packageDecl.path), sources = sources, paths = paths)
    )
    return compileProjectToNativeWithShape(
      packages,
      outputPath,
      stdlibFiles,
      triple,
      optLevel,
      clangFlags,
      defines,
      activeFeatures,
      declaredFeatures,
      "",
      contractsEnabled,
      shape
    )
  }
  val fe = match nativeSourceFrontEnd(source, stdlibFiles, triple, defines, path, shape, activeFeatures, declaredFeatures, printDiagnostics()) {
    case Some(f) -> f
    case None -> return false
  }
  val userFile0 = fe.file
  val componentPkgs = fe.componentPkgs
  val stdlib = fe.stdlib
  val importedPkgs = stdlib.importedPkgs
  val stdlibByPkg = stdlib.byPkg

  // Middle end (`Lyric.Pipeline` owns the order).  An error from any pass,
  // the type check included, fails the build before codegen, as on the
  // managed targets (#7910).  The imported interface and record declarations
  // are those the pipeline's lowerings read; generics are instantiated from
  // the typed IR (`Lyric.Tir.Mono`), so no imported generic body is fed in.
  val importedDecls = flattenImportedItems(importedPkgs)
  val noDeriveImports: List[Item] = newList()
  val sourceFiles: List[SourceFile] = newList()
  sourceFiles.add(userFile0)
  val templates = nativeAspectTemplates(sourceFiles, pipeNewDepDefaults())
  val noSingleFileFiles: List[String] = newList()
  // #7198, audited in #7201: native has no protected region for a suspend
  // to sit inside.  `try`/`catch`/`throw` are not lowered at all (D-N-003: a
  // panic aborts, nothing unwinds), so codegen rejects them with N0007
  // before an `await` could ever be placed in one.  `true` keeps F0045 in
  // front of that, reporting the `?` shape at its own position, and means
  // F0045 accepts and rejects the same programs on every target.
  val optsCheckedOut: List[SourceFile] = newList()
  val optsRecvOut: Map[String, String] = newMap()
  val optsCallees: Map[String, String] = newMap()
  val optsRangeSubjects: Map[String, String] = newMap()
  val optsTirOut: List[TirBuild.PackageBuild] = newList()
  val tirInterner: List[DefPathInterner] = newList()
  tirInterner.add(newDefPathInterner())
  val optsGenericItems: List[Item] = newList()
  val opts = nativeMiddleEndOptions(
    path,
    noSingleFileFiles,
    optsCheckedOut,
    optsRecvOut,
    optsGenericItems,
    newList(),
    "",
    contractsEnabled,
    false,
    newList(),
    optsCallees,
    true,
    optsTirOut,
    sharedInterner = tirInterner,
    rangeSubjectsOut = optsRangeSubjects
  )
  val userFileChecked = match pipeMiddleEnd(hoistInferredValInits(userFile0, importedPkgs, path), importedPkgs, noDeriveImports, pipeInterfaceDecls(importedDecls), pipeRecordDecls(importedDecls), templates, opts, None) {
    case Some(f) -> f
    case None -> return false
  }
  val userFile = lowerConfigBlocksNative(withGenericItems(userFileChecked, optsGenericItems))
  val userPkg = dottedPath(userFile.packageDecl.path)

  // Transitive stdlib import closure, in deterministic worklist order.
  val toBundle: List[SourceFile] = newList()
  val stdBuilds: List[TirBuild.PackageBuild] = newList()
  val seen: Map[String, Bool] = newMap()
  val worklist: List[String] = newList()
  var ui = 0
  while ui < userFile.imports.count {
    worklist.add(dottedPath(userFile.imports[ui].path))
    ui = ui + 1
  }
  // `Std.Core` (`Option`/`Result`) is an implicit prelude (#8256): a program
  // that never imports it still names its types, as on the managed targets.
  if userPkg != "Std.Core" {
    worklist.add("Std.Core")
  }
  // `format1`-`format4` lower to `Std.String.formatArgs` (#7840).
  if pipeUsesFormatBuiltin(userFile) {
    worklist.add("Std.String")
  }
  var wi = 0
  while wi < worklist.count {
    val pkg = worklist[wi]
    wi = wi + 1
    if not seen.containsKey(pkg) {
      seen.add(pkg, true)
      match mapGet(stdlibByPkg, pkg) {
        case Some(f) -> {
          // Stdlib contracts are always enabled regardless of the consumer's
          // [contracts] enabled setting (#7748); the typed IR lowers them, and
          // the reachability walk reads the clauses themselves.
          val stdChecked = match checkBundledStdlibPackage(pkg, f, stdlib) {
            case Some(lowered) -> lowered
            case None -> return false
          }
          // The typed build checks the package, and reachability reads the file with
          // the paths as that check expanded them (`Std.Console.println` for
          // `Console.println`).
          val expanded: List[SourceFile] = newList()
          match bundledTirOf(pkg, f, stdlib, tirInterner[0], expanded) {
            case Some(pb) -> stdBuilds.add(pb)
            case None -> ()
          }
          val stdExpanded = if expanded.count > 0 { expanded[0] } else { stdChecked }
          // `formatN` lowers here too (#7984), and links `Std.String` in.
          val stdFormatted = pipeLowerFormatBuiltins(normalizeDeclarations(stdExpanded, newList()))
          if pipeUsesFormatBuiltin(stdFormatted) {
            worklist.add("Std.String")
          }
          toBundle.add(stdFormatted)
          var fi = 0
          while fi < f.imports.count {
            worklist.add(dottedPath(f.imports[fi].path))
            fi = fi + 1
          }
        }
        case None -> {
          if isStdlibPackageName(pkg) {
            reportMissingStdlibPackage(pkg, stdlib)
            return false
          }
        }
      }
    }
  }

  // Function-granularity reachability: canonical id = "Pkg.name/arity".
  // `resolve` mirrors the codegen's two-step lookup (caller-package
  // qualified first, then the key as written).
  val canonical: Map[String, String] = newMap()
  val bareTrailing: Map[String, List[String]] = newMap()
  registerFileFns(userFile, canonical, bareTrailing)
  var bi = 0
  while bi < toBundle.count {
    registerFileFns(toBundle[bi], canonical, bareTrailing)
    bi = bi + 1
  }

  // Reachable function ids, plus an `impl:<Pkg>.<Record>` marker per bundled
  // impl whose record is constructed (`noteConstructedImplType`).
  val reachable: Map[String, Bool] = newMap()
  val fnWorklist: List[String] = newList()
  var gi = 0
  while gi < userFile.items.count {
    match userFile.items[gi].kind {
      case IFunc(decl) -> {
        val selfId = userPkg + "." + decl.name + "/" + decl.params.count.toString()
        if not reachable.containsKey(selfId) {
          reachable.add(selfId, true)
          fnWorklist.add(selfId)
        }
      }
      case _ -> {
      }
    }
    gi = gi + 1
  }
  // Bodies indexed by canonical id so the walk can chase callees.
  val bodyIndex: Map[String, FunctionDecl] = newMap()
  val pkgOfId: Map[String, String] = newMap()
  val prune1 = emptyPruneIndex()
  indexFileFns(userFile, bodyIndex, pkgOfId)
  indexFileRecvClasses(userFile, optsRecvOut, prune1)
  indexNominalNames(userFile, prune1.nominal)
  seedImplMethods(userFile, bodyIndex, pkgOfId, reachable, fnWorklist)
  seedFieldDefaults(userFile, prune1)
  var bi2 = 0
  while bi2 < toBundle.count {
    indexFileFns(toBundle[bi2], bodyIndex, pkgOfId)
    indexNominalNames(toBundle[bi2], prune1.nominal)
    seedFieldDefaults(toBundle[bi2], prune1)
    bi2 = bi2 + 1
  }
  val pkgImports: Map[String, List[String]] = newMap()
  addPkgImports(pkgImports, userFile)
  addPkgReexports(prune1.reexports, userFile)
  var bi3 = 0
  while bi3 < toBundle.count {
    addPkgImports(pkgImports, toBundle[bi3])
    addPkgReexports(prune1.reexports, toBundle[bi3])
    bi3 = bi3 + 1
  }
  val implTypes: Map[String, BundledImpl] = newMap()
  var bi4 = 0
  while bi4 < toBundle.count {
    indexBundledImpls(toBundle[bi4], implTypes)
    bi4 = bi4 + 1
  }
  walkReachableFns(fnWorklist, canonical, bareTrailing, bodyIndex, pkgOfId, reachable, pkgImports, implTypes, prune1)

  // Assemble the codegen units: the user package in full, then each
  // bundled package's reachable slice.
  val units: List[CodegenUnit] = newList()
  var tirInputs: List[LlvmTir.TirUnitInput] = newList()
  val tirByPkg: Map[String, List[LlvmTir.TirUnitInput]] = newMap()
  if optsTirOut.count > 0 {
    val builds: List[TirBuild.PackageBuild] = newList()
    builds.add(optsTirOut[0])
    for pb in stdBuilds {
      builds.add(pb)
    }
    val arith: Map[String, Bool] = newMap()
    arith.add(optsTirOut[0].pkg.name, not hasWrappingArith(userFile))
    val releaseElided: Map[String, Bool] = newMap()
    releaseElided.add(optsTirOut[0].pkg.name, releaseElides(userFile.fileAnnotations))
    val subjects: Map[String, Map[String, String]] = newMap()
    subjects.add(optsTirOut[0].pkg.name, optsRangeSubjects)
    val monoDiags: List[Diagnostic] = newList()
    val monoInputs = monoTirInputs(tirInterner[0], builds, arith, subjects, contractsEnabled, releaseElided, monoDiags)
    if monoDiags.count > 0 {
      val monoFiles: List[String] = newList()
      val _ = pipeGateTo(printDiagnostics(), "", monoFiles, monoDiags)
      return false
    }
    val fullPkgs: Map[String, Bool] = newMap()
    fullPkgs.add(userPkg, true)
    val visitedTir: Map[Int, Bool] = newMap()
    var tirRoots = tirCalleeRoots(monoInputs, reachable, fullPkgs, visitedTir)
    while tirRoots.count > 0 {
      walkReachableFns(tirRoots, canonical, bareTrailing, bodyIndex, pkgOfId, reachable, pkgImports, implTypes, prune1)
      tirRoots = tirCalleeRoots(monoInputs, reachable, fullPkgs, visitedTir)
    }
    tirInputs = match mapGet(monoInputs, optsTirOut[0].pkg.name) { case Some(t) -> t; case None -> newList() }
    for pb in stdBuilds {
      match mapGet(monoInputs, pb.pkg.name) {
        case Some(t) -> tirByPkg.add(pb.pkg.name, t)
        case None -> ()
      }
    }
  }
  val userTyped = if optsTirOut.count > 0 { Some(value = declarationsOfBuild(optsTirOut[0])) } else { None }
  units.add(unitOf(userFile, reachable, true, false, tirInputs, userTyped))
  appendBundledUnits(toBundle, reachable, units, tirByPkg, declarationsByPkg(stdBuilds))

  val sourceFiles: List[SourceFile] = newList()
  sourceFiles.add(userFile)
  for f in toBundle {
    sourceFiles.add(f)
  }
  val noUsed: List[PrebuiltPackage] = newList()
  val entryPkg = if fileHasTopLevelMain(userFile) { userPkg } else { "" }
  val initOrder = initOrderOfPackages(noUsed, sourceFiles, entryPkg)
  linkAndEmitNative(
    units,
    1,
    outputPath,
    triple,
    optLevel,
    clangFlags,
    shape,
    componentPkgs,
    pluginAbiFingerprint(stdlibFiles),
    None,
    initOrder
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.35. Multi-package native project build (#6809): the native analog of
// `Msil.Bridge.compileProjectToMsilWithRestoredAndVersion` /
// `Jvm.Bridge.compileProjectToJarBundledWithRestored` for a project's OWN
// `[project.packages]` and those of its path and workspace dependencies.
// Native has no restored-binary concept: like the `Std.*` stdlib sources, a
// dependency is compiled from source, and the CLI passes its packages in as
// further `NativeSourcePackage` entries, each with its own features (#7833).
// ─────────────────────────────────────────────────────────────────────────────
/// One package of a native project build as its files: `sources` in the
/// package's order, each parsed as its own file of the package
/// (`Lyric.Pipeline.pipeParsePackageTo`, docs/19 §4, the step the MSIL/JVM
/// project bridges share).  `paths[i]` (#6824 item 1) is file `i`'s on-disk
/// path ("" or missing: unknown, a synthetic/ad-hoc source), which every
/// diagnostic in that file names.
pub record NativeSourcePackage {
  name: String
  sources: List[String]
  paths: List[String] = newList()
  /// `name` is a manifest entry's, so even a package of one file is held to
  /// it (B0013); otherwise a package of one file takes the name it declares.
  nameFromManifest: Bool = false
  /// `Lyric.Pipeline.MiddleEndOptions.ioForbiddenReason` for the package
  /// (`[layers]`, D149); "" when it may do I/O.
  ioForbiddenReason: String = ""
  /// The proofs `lyric build --prove` holds for the package (docs/70 §10.3, D1187).
  proofs: Option[PackageProofs] = None
  /// The `@cfg` features a dependency package is erased with: its own
  /// manifest's (#7833).  None for the project's own packages, which use the
  /// build's features.
  features: Option[PackageFeatureSet] = None
}

/// `provider` without the standard library's collection externs: their bodies are host bindings, which native code
/// generation replaces by name, so no interface carries one and none is missing.
func withoutHostIntrinsics(
  provider: in (SymbolId, String) -> Option[TirBuild.CarriedBody], interner: in DefPathInterner
): (SymbolId, String) -> Option[TirBuild.CarriedBody] {
  { sym: SymbolId, consumer: String ->
    val none: Option[TirBuild.CarriedBody] = None
    match defPathKeyOf(interner, sym) {
      case Some(key) -> if isHostCollectionExtern(key) { none } else { provider(sym, consumer) }
      case None -> provider(sym, consumer)
    }
  }
}

/// The DefPath keys of every function the interfaces of `packages` declare, private ones included.
func carriedCalleeKeys(packages: in List[PrebuiltPackage]): List[String] {
  val keys: List[String] = newList()
  for p in packages {
    for d in p.dep.iface.decls {
      if ifKindCode(d.kind) == ifKindCode(IfKFunc) {
        keys.add(defPathKey(d.path))
      }
    }
  }
  keys
}

func isHostCollectionExtern(key: in String): Bool {
  val prefix = "Std.CollectionsHost::"
  if not Str.startsWith(key, prefix) {
    return false
  }
  val rest = Str.substring(key, prefix.length)
  val name = match Str.indexOf(rest, "(") { case Some(at) -> Str.substring(rest, 0, at); case None -> rest }
  name == "newList" or name == "newListWithCapacity" or name == "newMap" or name == "tryGetValue" or
    name == "dictGetKeys" or
    name == "dictGetValues"
}

/// Whether every source of `pkg` is a `_kernel_native/` file.
func isNativeKernelPackage(pkg: in NativeSourcePackage): Bool {
  if pkg.paths.count == 0 {
    return false
  }
  for path in pkg.paths {
    if not Str.contains(Str.replace(path, "\\", "/"), "/_kernel_native/") {
      return false
    }
  }
  true
}

/// True for a package that came from a dependency of the project (it has its
/// own manifest's `@cfg` features), not one of the project's own packages.
func isDependencyPackage(pkg: in NativeSourcePackage): Bool {
  match pkg.features {
    case Some(_) -> true
    case None -> false
  }
}

/// True when `file` declares a top-level `func main` — the project entry
/// package marker for a multi-package native build.  Mirrors
/// `Jvm.Bridge.fileHasTopLevelMain` (package-private there too; duplicated
/// rather than cross-imported to avoid a `Lyric.LlvmBridge` -> `Jvm.Bridge`
/// layering dependency for four lines of logic).
func fileHasTopLevelMain(file: in SourceFile): Bool {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if decl.name == "main" {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// #6824 item 1: package `i`'s diagnostic label for a diagnostic whose file
// is unknown — its path when it is one known file, else its bare name —
// matching the MSIL/JVM bridges (`Lyric.Pipeline.pipePackageLabel`).
func nativePkgLabelAt(packages: in List[NativeSourcePackage], i: in Int): String {
  val p = packages[i]
  pipePackageLabel(p.name, p.sources, p.paths)
}

// Package `i`'s file paths by file id, which name the file of each of its
// diagnostics; empty when `i` is past `packages`.
func nativePkgFilesAt(packages: in List[NativeSourcePackage], i: in Int): List[String] {
  if i < packages.count {
    packages[i].paths
  } else {
    newList()
  }
}

/// Compile a project's own packages (`packages`, in manifest declaration
/// order — list position does NOT determine the entry point; the package
/// declaring a top-level `func main` is auto-detected via
/// `fileHasTopLevelMain` and always emitted first, regardless of where it
/// falls in `packages`) plus the bundled stdlib closure into one native
/// binary.
///
/// A package of the project itself (`features` is `None`) is always fully
/// lowered (`lowerAll = true` in `unitOf` terms), exactly like the
/// single-source path's own package: the project's own packages are the
/// "user code" whose declared functions must all be available to each other
/// and to the entry point.  A DEPENDENCY package (`features` is `Some`, #8429)
/// is lowered by reachability like the bundled stdlib closure, rooted at the
/// project's own packages, so an extern it declares and nothing reachable
/// calls never names its `@library`, and its unreached code is not compiled.
/// Its record methods, protected types and impls follow `PruneIndex`.  A
/// wasm32 `module` or `component` build exports every `pub` function of every
/// package, so it lowers dependencies in full.  Reachability gating on the
/// stdlib closure means an unreached stdlib construct the codegen cannot yet
/// lower never blocks a project build that never calls it.
///
/// Every own package sees every OTHER own package's `pub`-AND-`internal`
/// surface as an `ImportedPackage` (`pipeIsCrossPackageItemProject`, #6580 —
/// a bundled stdlib package's cross-package items stay pub-only via
/// `pipeIsCrossPackageItem`), so `Web.OpenApi` importing `Web` (a
/// same-manifest import cycle, per the JVM bridge's
/// `compileProjectToJarBundledWithRestored` precedent for the identical
/// shape) resolves cleanly.  `triple` / `optLevel` / `extraClangFlags`
/// forward to `linkAndEmitNative` unchanged.
pub func compileProjectToNativeWithFlags(
  packages: in List[NativeSourcePackage],
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool = true,
): Bool {
  compileProjectToNativeWithShape(
    packages,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    activeFeatures,
    declaredFeatures,
    packageVersion,
    contractsEnabled,
    ""
  )
}

/// `compileProjectToNativeWithFlags` with the output shape (see
/// `compileToNativeWithShape`).
pub func compileProjectToNativeWithShape(
  packages: in List[NativeSourcePackage],
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool,
  shape: in String,
): Bool {
  val mode = Environment.getVarOrDefault(prebuiltSwitch, "")
  val prebuiltDir = Environment.getVarOrDefault(prebuiltDirSwitch, "")
  val libraryDir = Environment.getVarOrDefault(libraryDirSwitch, "")
  val flags: List[String] = newList()
  for f in extraClangFlags {
    flags.add(f)
  }
  if (mode.length > 0 or prebuiltDir.length > 0) and Environment.getVarOrDefault(prebuiltSanitizeSwitch, "") == "1" {
    flags.add("-fsanitize=address")
  }
  if libraryDir.length > 0 {
    if shape.length > 0 {
      Console.error("error[N0027]: " + libraryDirSwitch + " builds libraries, not a wasm32 module or component")
      return false
    }
    // A published library the project depends on is read from its satellite, not built.
    val deps = match loadPrebuiltDependencies(prebuiltDir, packages) { case Some(d) -> d; case None -> return false }
    return compileLibraryArchives(
      libraryDir,
      deps.sourced,
      deps.loaded,
      stdlibFiles,
      triple,
      optLevel,
      flags,
      defines,
      activeFeatures,
      declaredFeatures,
      packageVersion,
      contractsEnabled
    )
  }
  val lto = ltoRequested()
  if lto and shape.length > 0 {
    Console.error(ltoShapeError)
    return false
  }
  // A dependency package given no sources is consumed from `prebuiltDir` (docs/76 N-P1), by an executable or a
  // wasm32 module or component.
  if prebuiltDir.length > 0 and (shape.length == 0 or isWasmShape(shape)) {
    return compileAgainstPrebuilt(
      prebuiltDir,
      packages,
      outputPath,
      stdlibFiles,
      triple,
      optLevel,
      flags,
      defines,
      activeFeatures,
      declaredFeatures,
      packageVersion,
      contractsEnabled,
      lto,
      shape
    )
  }
  if mode.length > 0 and shape.length == 0 {
    return compileWithPrebuiltDependencies(
      packages,
      outputPath,
      stdlibFiles,
      triple,
      optLevel,
      flags,
      defines,
      activeFeatures,
      declaredFeatures,
      packageVersion,
      contractsEnabled,
      mode
    )
  }
  compileNativeProject(
    packages,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    activeFeatures,
    declaredFeatures,
    packageVersion,
    contractsEnabled,
    shape,
    if lto {
      Some(value = PrebuiltLink(library = "", elsewhere = newList(), archives = newList(), lto = true))
    } else {
      None
    }
  )
}

/// The standard-library packages the wasm32 `module` shape replaces with a browser-host kernel
/// (`_kernel_wasm_module/`), which the prebuilt set, compiled for executables, does not hold.
func moduleTwinPackages(stdlibFiles: in List[NativeStdlibFile]): Map[String, Bool] {
  val twins: Map[String, Bool] = newMap()
  for f in stdlibFiles {
    if Str.contains(f.path, "_kernel_wasm_module") {
      twins[dottedPath(parse(f.source).file.packageDecl.path)] = true
    }
  }
  twins
}

/// Whether the import closure of `packages` reaches a prebuilt package that must be compiled from source, or one
/// named in `replaced`.
func needsStdlibSource(
  stdlib: in List[PrebuiltPackage],
  packages: in List[NativeSourcePackage],
  libraries: in List[PrebuiltPackage],
  replaced: in Map[String, Bool],
): Bool {
  if stdlib.count == 0 {
    return false
  }
  val files: List[SourceFile] = newList()
  for p in packages {
    for s in p.sources {
      files.add(parse(s).file)
    }
  }
  for p in stdlibClosureOf(stdlib, files, libraries) {
    if p.buildRecord.sourceOnly or replaced.containsKey(p.name) {
      return true
    }
  }
  false
}

func compileNativeProject(
  packages: in List[NativeSourcePackage],
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool,
  shape: in String,
  link: in Option[PrebuiltLink],
): Bool {
  val libraries: List[PrebuiltPackage] = match link { case Some(l) -> l.loaded; case None -> newList() }
  val buildsStdlib = match link { case Some(l) -> l.stdlibDir.length > 0; case None -> false }
  // A wasm32 module or component that links published libraries links the prebuilt standard library, as an executable
  // does: the libraries' archives refer to one definition of each of its symbols.
  val linksShapedLibraries = libraries.count > 0 and isWasmShape(shape)
  val stdlibDir = if buildsStdlib {
    ""
  } else {
    nativeStdlibDirFor(triple, if linksShapedLibraries { "" } else { shape })
  }
  val ltoStdlib = match link { case Some(l) -> l.lto; case None -> false }
  val prebuiltStdlib: List[PrebuiltPackage] = if stdlibDir.length > 0 {
    val archive = Path.join(stdlibDir, if ltoStdlib { nativeStdlibLtoArchive } else { nativeStdlibArchive })
    match loadPrebuiltStdlib(stdlibDir, archive, ltoStdlib, nativeCompilerId()) {
      case Ok(packages0) -> packages0
      case Err(why) -> {
        Console.error(why)
        return false
      }
    }
  } else {
    newList()
  }
  // A program that reaches a package the set cannot serve compiles the whole standard library from source.
  val twins = if linksShapedLibraries and parseShapeSpec(shape).base == "module" {
    moduleTwinPackages(stdlibFiles)
  } else {
    newMap()
  }
  val stdlibPackages: List[PrebuiltPackage] = if needsStdlibSource(prebuiltStdlib, packages, libraries, twins) {
    newList()
  } else {
    prebuiltStdlib
  }
  var abiErrors = 0
  if ltoStdlib {
    for p in stdlibPackages {
      match ltoVersionProblem(p.name, p.buildRecord.llvmMajor, linkerClangMajor(triple)) {
        case Some(why) -> {
          Console.error(why)
          return false
        }
        case None -> ()
      }
    }
  }
  for p in stdlibPackages {
    for e in abiMismatchErrors(p.buildRecord, runtimeAbiVersion, nativeAbiVersion) {
      Console.error(e)
      abiErrors = abiErrors + 1
    }
  }
  if abiErrors > 0 {
    return false
  }
  val prebuilt: List[PrebuiltPackage] = newList()
  for p in libraries {
    prebuilt.add(p)
  }
  for p in stdlibPackages {
    prebuilt.add(p)
  }
  // With the standard library prebuilt, no source of it is read.
  val sourceFiles: List[NativeStdlibFile] = if stdlibPackages.count > 0 { newList() } else { stdlibFiles }
  val libraryRoot = match link {
    case Some(l) -> if l.stdlibDir.length > 0 { everyPackage } else { l.library }
    case None -> ""
  }
  val fe = match nativeProjectFrontEnd(packages, sourceFiles, triple, defines, activeFeatures, declaredFeatures, packageVersion, shape, printDiagnostics(), prebuilt, libraryRoot) {
    case Some(f) -> f
    case None -> return false
  }
  val checkOrder = match pipeDependencyOrder(printDiagnostics(), fe.ownFiles) {
    case Some(o) -> o
    case None -> return false
  }
  val ownFiles0: List[SourceFile] = newList()
  val templateFiles: List[SourceFile] = newList()
  val pk: List[NativeSourcePackage] = newList()
  for oi in checkOrder {
    ownFiles0.add(fe.ownFiles[oi])
    templateFiles.add(fe.templateFiles[oi])
    if oi < packages.count {
      pk.add(packages[oi])
    }
  }
  val importedPkgs = fe.importedPkgs
  val stdlib = fe.stdlib
  val stdlibByPkg = stdlib.byPkg
  // The prebuilt packages code is generated against: the standard library's import closure (dependencies first), then
  // the libraries.
  val used: List[PrebuiltPackage] = newList()
  val usedFiles: List[SourceFile] = newList()
  val prebuiltNames: Map[String, Bool] = newMap()
  val prebuiltFileByPkg: Map[String, SourceFile] = newMap()
  var pfx = 0
  while pfx < prebuilt.count {
    prebuiltFileByPkg.add(prebuilt[pfx].name, fe.prebuiltFiles[pfx])
    pfx = pfx + 1
  }
  val closure = stdlibClosureOf(stdlibPackages, ownFiles0, libraries)
  for p in closure {
    used.add(p)
  }
  for p in libraries {
    used.add(p)
  }
  for p in used {
    prebuiltNames[p.name] = true
    match mapGet(prebuiltFileByPkg, p.name) {
      case Some(f) -> usedFiles.add(f)
      case None -> panic("Lyric.LlvmBridge: no interface items for the prebuilt package " + p.name)
    }
  }
  val componentPkgs = fe.componentPkgs

  // Middle-end every own file against the shared stdlib+sibling pool.
  val ownFiles: List[SourceFile] = newList()
  val ownTir: List[List[LlvmTir.TirUnitInput]] = newList()
  // The built TIR of each own package, with the index of its entry in `ownTir`, and the bundled
  // packages' (`stdBuilds`): all are checked with `projInterner` so `pipeMonoTir` reads the project as
  // one program.
  val projInterner: List[DefPathInterner] = newList()
  projInterner.add(newDefPathInterner())
  val ownBuilds: List[TirBuild.PackageBuild] = newList()
  val ownBuildIdx: List[Int] = newList()
  val ownArith: Map[String, Bool] = newMap()
  val ownReleaseElided: Map[String, Bool] = newMap()
  val ownRangeSubjects: Map[String, Map[String, String]] = newMap()
  val stdBuilds: List[TirBuild.PackageBuild] = newList()
  // Each own file's `memberRecvClassesOut` (#8413), parallel to `ownFiles`.
  val ownRecvClasses: List[Map[String, String]] = newList()
  val noDeriveImports: List[Item] = newList()
  val importedDecls = flattenImportedItems(importedPkgs)
  val importedInterfaceDecls = pipeInterfaceDecls(importedDecls)
  val importedRecordDecls = pipeRecordDecls(importedDecls)
  // Collected before any package is checked, since the weave runs ahead of the check (D392).
  val templates = nativeAspectTemplates(ownFiles0, fe.depDefaults)
  val foreignRecords: List[ForeignValueRecord] = newList()
  val ifaceFiles: List[NativeInterfaceFile] = newList()
  // One store of the defaults the packages carry, shared by the packages of the build, so a call that
  // leaves out an argument a sibling package declares reads the default that package's interface
  // carries, as a dotnet or JVM project build does (D617).
  val projDepDefaults = fe.depDefaults
  // The packages built from source here that a prebuilt library was compiled against: each is checked against what
  // the library relies on as soon as its interface is built (docs/76 §4.3).
  val sourceDeps: Map[String, Bool] = newMap()
  val libraryDeps = dependenciesOfPrebuilt(libraries)
  for p in pk {
    if libraryDeps.containsKey(p.name) {
      sourceDeps[p.name] = true
    }
  }
  val checkedSourceDeps: Map[String, Bool] = newMap()
  var mei = 0
  while mei < ownFiles0.count {
    // #6824 items 1/2: same label/files attribution as the parse and
    // rewrite phases above — covers typecheck, modecheck, contract
    // elaboration, propagation, mono, AND weave in one place, since the
    // native bridge folds all of them into `pipeMiddleEnd` (docs/63 §9.6:
    // native has no separate weave phase the way `Msil.Bridge`/`Jvm.Bridge`
    // do).  Previously always `pkgLabel = ""` with no line translation.
    // #7198: see the other `MiddleEndOptions` construction site in this file.
    val optsCheckedOut: List[SourceFile] = newList()
    val optsRecvOut: Map[String, String] = newMap()
    val optsCallees: Map[String, String] = newMap()
    val optsRangeSubjects: Map[String, String] = newMap()
    val optsGenericItems: List[Item] = newList()
    val optsForeignRecords: List[ForeignValueRecord] = newList()
    val optsIface: List[IfaceBuild.IfaceOutcome] = newList()
    val optsTirOut: List[TirBuild.PackageBuild] = newList()
    val isRootLibrary = match link {
      case Some(l) -> mei < ownFiles0.count and
        l.library == dottedPath(ownFiles0[mei].packageDecl.path)
      case None -> false
    }
    val ownLibrary = mei < pk.count and (isRootLibrary or not isDependencyPackage(pk[mei]))
    // A dependency a prebuilt library was compiled against gets an interface too, to be checked, but none written.
    val checksSource = sourceDeps.containsKey(dottedPath(ownFiles0[mei].packageDecl.path))
    val opts = nativeMiddleEndOptions(
      nativePkgLabelAt(pk, mei),
      nativePkgFilesAt(pk, mei),
      optsCheckedOut,
      optsRecvOut,
      optsGenericItems,
      optsForeignRecords,
      if mei < pk.count { pk[mei].ioForbiddenReason } else { "" },
      contractsEnabled,
      ownLibrary or checksSource,
      optsIface,
      optsCallees,
      true,
      optsTirOut,
      projDepDefaults,
      projInterner,
      optsRangeSubjects,
      if mei < pk.count { pk[mei].proofs } else { None },
      Some(value = templateFiles[mei]),
      // The standard-library build never mode-checks the `_kernel_native` files: they are the audited FFI boundary,
      // which the mode checker's raw-pointer rules (N0100) leave to them.  Every other file is checked.
      buildsStdlib and mei < pk.count and isNativeKernelPackage(pk[mei])
    )
    val checked = match pipeMiddleEnd(hoistInferredValInits(ownFiles0[mei], importedPkgs, nativePkgLabelAt(pk, mei)), importedPkgs, noDeriveImports, importedInterfaceDecls, importedRecordDecls, templates, opts, None) {
      case Some(f) -> f
      case None -> return false
    }
    // The pipeline drops the generic functions; put the visible ones back so
    // codegen declares them and the reachability walk reads their bodies.
    // A default expression is lowered where the record is built or the
    // function called, as the package that declares it
    // (`Lyric.LlvmCodegen.enterDeclaringPkg`); its callees are also written
    // package-qualified here (#8850).
    ownFiles.add(lowerConfigBlocksNative(withGenericItems(qualifyDefaultCallees(checked, optsCallees), optsGenericItems)))
    val ownFeatures = match (if mei < pk.count { pk[mei].features } else { None }) {
      case Some(pf) -> pf.active
      case None -> activeFeatures
    }
    val recordedDefines = BD.effectiveDefines("native", BD.withWellKnownDefines(packageVersion, defines))
    match IfaceBuild.builtBytesOf(optsIface) {
      case Some(bytes) -> match IfaceBuild.withBuildInfoBytes(bytes, packageVersion, ownFeatures, recordedDefines) {
        case Ok(versioned) -> {
          val name = dottedPath(ownFiles0[mei].packageDecl.path)
          if ownLibrary {
            ifaceFiles.add(NativeInterfaceFile(pkg = name, bytes = versioned))
          }
          if checksSource {
            if not checkSourceDependency(libraries, name, versioned) {
              return false
            }
            checkedSourceDeps[name] = true
          }
        }
        case Err(why) -> {
          val problems: List[Diagnostic] = newList()
          problems.add(
            errorDiagnostic(
              "I0005",
              "the interface of " + dottedPath(ownFiles0[mei].packageDecl.path) + " could not record its version: " + why,
              pointSpan(initialPosition())
            )
          )
          val _ = DiagUtil.diagReportAndAbort(problems)
          return false
        }
      }
      case None -> ()
    }
    val ownTirInputs: List[LlvmTir.TirUnitInput] = newList()
    if optsTirOut.count > 0 {
      ownBuilds.add(optsTirOut[0])
      ownBuildIdx.add(ownTir.count)
      ownArith.add(optsTirOut[0].pkg.name, not hasWrappingArith(checked))
      ownReleaseElided.add(optsTirOut[0].pkg.name, releaseElides(checked.fileAnnotations))
      ownRangeSubjects.add(optsTirOut[0].pkg.name, optsRangeSubjects)
    }
    ownTir.add(ownTirInputs)
    ownRecvClasses.add(optsRecvOut)
    for fr in optsForeignRecords {
      foreignRecords.add(fr)
    }
    mei = mei + 1
  }
  for name in mapKeys(sourceDeps) {
    if not checkedSourceDeps.containsKey(name) {
      Console.error(
        "error[B0068]: no interface could be built for '" + name + "', which a prebuilt library was compiled against, " +
          "so the two cannot be checked against each other"
      )
      return false
    }
  }
  withForeignValueRecords(ownFiles, foreignRecords)

  // Transitive stdlib import closure across every own package's imports.
  val toBundle: List[SourceFile] = newList()
  val tirByPkg: Map[String, List[LlvmTir.TirUnitInput]] = newMap()
  val seen: Map[String, Bool] = newMap()
  val worklist: List[String] = newList()
  var ofi = 0
  while ofi < ownFiles.count {
    var ui = 0
    while ui < ownFiles[ofi].imports.count {
      worklist.add(dottedPath(ownFiles[ofi].imports[ui].path))
      ui = ui + 1
    }
    // `format1`-`format4` lower to `Std.String.formatArgs` (#7840).
    if pipeUsesFormatBuiltin(ownFiles[ofi]) {
      worklist.add("Std.String")
    }
    // `Std.Core` is an implicit prelude (#8256).
    if dottedPath(ownFiles[ofi].packageDecl.path) != "Std.Core" {
      worklist.add("Std.Core")
    }
    ofi = ofi + 1
  }
  for p in prebuilt {
    for sp0 in p.buildRecord.stdPackages {
      worklist.add(sp0)
    }
  }
  // A library may declare packages under `Std.` itself (`Std.Logging` in lyric-logging): they are the project's
  // own, not the standard library's, which the standard library's own build is the one exception to.
  if not buildsStdlib {
    for own in ownFiles {
      seen.add(dottedPath(own.packageDecl.path), true)
    }
  }
  var wi = 0
  while wi < worklist.count {
    val pkg = worklist[wi]
    wi = wi + 1
    if not seen.containsKey(pkg) {
      seen.add(pkg, true)
      match mapGet(stdlibByPkg, pkg) {
        case Some(f) -> {
          // Stdlib contracts are always enabled (#7748).
          val stdChecked = match checkBundledStdlibPackage(pkg, f, stdlib) {
            case Some(lowered) -> lowered
            case None -> return false
          }
          // The typed build checks the package, and reachability reads the file with
          // the paths as that check expanded them (`Std.Console.println` for
          // `Console.println`).
          val expanded: List[SourceFile] = newList()
          match bundledTirOf(pkg, f, stdlib, projInterner[0], expanded) {
            case Some(pb) -> stdBuilds.add(pb)
            case None -> ()
          }
          val stdExpanded = if expanded.count > 0 { expanded[0] } else { stdChecked }
          // `formatN` lowers here too (#7984), and links `Std.String` in.
          val stdFormatted = pipeLowerFormatBuiltins(normalizeDeclarations(stdExpanded, newList()))
          if pipeUsesFormatBuiltin(stdFormatted) {
            worklist.add("Std.String")
          }
          toBundle.add(stdFormatted)
          var fi = 0
          while fi < f.imports.count {
            worklist.add(dottedPath(f.imports[fi].path))
            fi = fi + 1
          }
        }
        case None -> {
          // In the standard-library build the `Std.*` packages are the build's own.
          if isStdlibPackageName(pkg) and not prebuiltNames.containsKey(pkg) and not buildsStdlib {
            reportMissingStdlibPackage(pkg, stdlib)
            return false
          }
        }
      }
    }
  }

  // A dependency package is lowered by reachability like the bundled stdlib
  // (#8429), so an extern it declares but nothing reachable calls never names
  // its `@library`.  The project's own packages stay fully lowered.  A wasm32
  // `module` or `component` build exports every `pub` function of every
  // package it links, so there a dependency's functions are all roots.
  val shapeBase = parseShapeSpec(shape).base
  // A library build lowers its dependencies whole too: its own vtable thunks may call their impl methods, which
  // the partition then declares.
  val libraryBuild = match link { case Some(l) -> l.library.length > 0 or l.stdlibDir.length > 0; case None -> false }
  val pruneDeps = shapeBase != "module" and shapeBase != "component" and not libraryBuild
  // A package built into its own archive, or linked from one, is lowered whole: its archive defines every
  // export, and the program defines every standard-library function that archive names.
  val lowerWhole: Map[String, Bool] = newMap()
  match link {
    case Some(l) -> {
      if l.library.length > 0 {
        lowerWhole[l.library] = true
      }
      for n in l.elsewhere {
        lowerWhole[n] = true
      }
    }
    case None -> ()
  }
  // An archive names the symbols of a dependency built from source, so all of it is lowered.
  for n in mapKeys(sourceDeps) {
    lowerWhole[n] = true
  }
  val prunedPkg: List[Bool] = newList()
  var ppki = 0
  while ppki < ownFiles.count {
    val isDep = ppki < pk.count and isDependencyPackage(pk[ppki])
    prunedPkg.add(pruneDeps and isDep and not lowerWhole.containsKey(dottedPath(ownFiles[ppki].packageDecl.path)))
    ppki = ppki + 1
  }

  // Function-granularity reachability, rooted at every fully lowered own
  // package's functions, walking into the bundled stdlib closure.
  val canonical: Map[String, String] = newMap()
  val bareTrailing: Map[String, List[String]] = newMap()
  var rfi = 0
  while rfi < ownFiles.count {
    registerFileFns(ownFiles[rfi], canonical, bareTrailing)
    rfi = rfi + 1
  }
  var bi = 0
  while bi < toBundle.count {
    registerFileFns(toBundle[bi], canonical, bareTrailing)
    bi = bi + 1
  }

  // Reachable function ids, plus an `impl:<Pkg>.<Record>` marker per bundled
  // impl whose record is constructed (`noteConstructedImplType`).
  val reachable: Map[String, Bool] = newMap()
  val fnWorklist: List[String] = newList()
  var sfi = 0
  while sfi < ownFiles.count {
    val pkgName = dottedPath(ownFiles[sfi].packageDecl.path)
    var gi = 0
    while gi < ownFiles[sfi].items.count and not prunedPkg[sfi] {
      match ownFiles[sfi].items[gi].kind {
        case IFunc(decl) -> {
          val selfId = pkgName + "." + decl.name + "/" + decl.params.count.toString()
          if not reachable.containsKey(selfId) {
            reachable.add(selfId, true)
            fnWorklist.add(selfId)
          }
        }
        case _ -> {
        }
      }
      gi = gi + 1
    }
    sfi = sfi + 1
  }

  // Bodies indexed by canonical id so the walk can chase callees.
  val bodyIndex: Map[String, FunctionDecl] = newMap()
  val pkgOfId: Map[String, String] = newMap()
  val prune = emptyPruneIndex()
  var ifi = 0
  while ifi < ownFiles.count {
    indexFileFns(ownFiles[ifi], bodyIndex, pkgOfId)
    indexFileRecvClasses(ownFiles[ifi], ownRecvClasses[ifi], prune)
    indexNominalNames(ownFiles[ifi], prune.nominal)
    if prunedPkg[ifi] {
      indexPrunedFile(ownFiles[ifi], prune, bodyIndex, pkgOfId)
    } else {
      seedImplMethods(ownFiles[ifi], bodyIndex, pkgOfId, reachable, fnWorklist)
      seedFieldDefaults(ownFiles[ifi], prune)
    }
    ifi = ifi + 1
  }
  var bi2 = 0
  while bi2 < toBundle.count {
    indexFileFns(toBundle[bi2], bodyIndex, pkgOfId)
    indexNominalNames(toBundle[bi2], prune.nominal)
    seedFieldDefaults(toBundle[bi2], prune)
    bi2 = bi2 + 1
  }

  val pkgImports: Map[String, List[String]] = newMap()
  var pifi = 0
  while pifi < ownFiles.count {
    addPkgImports(pkgImports, ownFiles[pifi])
    addPkgReexports(prune.reexports, ownFiles[pifi])
    pifi = pifi + 1
  }
  var bi3 = 0
  while bi3 < toBundle.count {
    addPkgImports(pkgImports, toBundle[bi3])
    addPkgReexports(prune.reexports, toBundle[bi3])
    bi3 = bi3 + 1
  }

  val implTypes: Map[String, BundledImpl] = newMap()
  var bi4 = 0
  while bi4 < toBundle.count {
    indexBundledImpls(toBundle[bi4], implTypes)
    bi4 = bi4 + 1
  }
  var dpi = 0
  while dpi < ownFiles.count {
    if prunedPkg[dpi] {
      indexBundledImpls(ownFiles[dpi], implTypes)
    }
    dpi = dpi + 1
  }
  // A prebuilt archive's references into the standard library are roots: its code is not walked here.
  for p in used {
    rootStdSymbols(p.buildRecord, reachable, fnWorklist)
  }
  // Module values run before `main` whether or not anything reads them (D1726), so their initialisers are reached, in
  // pruned dependency packages too.  The standard library's values have no observable effect and are not forced.
  var svi = 0
  while svi < ownFiles.count {
    if prunedPkg[svi] {
      seedModuleValInits(ownFiles[svi], reachable, fnWorklist)
    }
    svi = svi + 1
  }
  walkReachableFns(fnWorklist, canonical, bareTrailing, bodyIndex, pkgOfId, reachable, pkgImports, implTypes, prune)

  // Assemble the codegen units: the package declaring a top-level `func
  // main` goes FIRST — `Lyric.LlvmCodegen`'s C-`main` synthesis only scans
  // `units[0]` for a zero-arg `main` (a carry-over single-file assumption:
  // the single-source path's own package is always unit 0), so a manifest's
  // `[project.packages]` table — which has no guaranteed declaration order
  // relative to which package holds `main` — must be reordered here rather
  // than in the codegen itself.  Mirrors
  // `Jvm.Bridge.compileProjectToJarBundledWithRestored`'s identical
  // "entry package is the one declaring func main" convention.  Falls back
  // to declaration order when no own package declares one (a library-only
  // project with no runnable entry point).
  var mainOwnIdx = -1
  var moi = 0
  while moi < ownFiles.count {
    // `ownFiles` is in dependency order, so the first package declaring `main` there can be a library the entry
    // imports (#10026).  The entry is the package listed first in the manifest that declares one, as on dotnet
    // (positional, #2885) and the JVM; any other package's `main` keeps its package-qualified symbol and stays an
    // ordinary function.
    if not (pruneDeps and moi < pk.count and isDependencyPackage(pk[moi])) and fileHasTopLevelMain(ownFiles[moi]) and (mainOwnIdx < 0 or checkOrder[moi] < checkOrder[mainOwnIdx]) {
      mainOwnIdx = moi
    }
    moi = moi + 1
  }
  if ownBuilds.count > 0 {
    val builds: List[TirBuild.PackageBuild] = newList()
    for pb in ownBuilds {
      builds.add(pb)
    }
    for pb in stdBuilds {
      builds.add(pb)
    }
    val monoDiags: List[Diagnostic] = newList()
    val heldBack: List[HeldBack] = newList()
    val carried: Option[(SymbolId, String) -> Option[TirBuild.CarriedBody]] = if used.count > 0 {
      Some(
        value = withoutHostIntrinsics(
          pipeCarriedProvider(
            projDepDefaults,
            projInterner[0],
            heldBack,
            contractsEnabled,
            false,
            ownReleaseElided,
            TirBuild.unionShapes(builds)
          ),
          projInterner[0]
        )
      )
    } else {
      None
    }
    val monoInputs = monoTirInputs(
      projInterner[0],
      builds,
      ownArith,
      ownRangeSubjects,
      contractsEnabled,
      ownReleaseElided,
      monoDiags,
      carried,
      carriedCalleeKeys(used),
      projDepDefaults
    )
    if heldBack.count > 0 {
      for h in heldBack {
        Console.error(
          "error[I0008]: the generic '" + keyWithoutParams(h.key) + "' of a prebuilt library cannot be specialised: " + h.why
        )
      }
      return false
    }
    if monoDiags.count > 0 {
      val monoFiles: List[String] = newList()
      val _ = pipeGateTo(printDiagnostics(), "", monoFiles, monoDiags)
      return false
    }
    val fullPkgs: Map[String, Bool] = newMap()
    var fpi = 0
    while fpi < ownFiles.count {
      if not prunedPkg[fpi] {
        val own = dottedPath(ownFiles[fpi].packageDecl.path)
        if not fullPkgs.containsKey(own) {
          fullPkgs.add(own, true)
        }
      }
      fpi = fpi + 1
    }
    val visitedTir: Map[Int, Bool] = newMap()
    var tirRoots = tirCalleeRoots(monoInputs, reachable, fullPkgs, visitedTir)
    while tirRoots.count > 0 {
      walkReachableFns(tirRoots, canonical, bareTrailing, bodyIndex, pkgOfId, reachable, pkgImports, implTypes, prune)
      tirRoots = tirCalleeRoots(monoInputs, reachable, fullPkgs, visitedTir)
    }
    var obi = 0
    while obi < ownBuilds.count {
      match mapGet(monoInputs, ownBuilds[obi].pkg.name) {
        case Some(t) -> {
          ownTir[ownBuildIdx[obi]] = t
        }
        case None -> ()
      }
      obi = obi + 1
    }
    for pb in stdBuilds {
      match mapGet(monoInputs, pb.pkg.name) {
        case Some(t) -> tirByPkg.add(pb.pkg.name, t)
        case None -> ()
      }
    }
  }
  val ownTyped: List[Option[NativeDeclarations]] = newList()
  for _ in ownFiles {
    val none: Option[NativeDeclarations] = None
    ownTyped.add(none)
  }
  var tbi = 0
  while tbi < ownBuilds.count {
    ownTyped[ownBuildIdx[tbi]] = Some(value = declarationsOfBuild(ownBuilds[tbi]))
    tbi = tbi + 1
  }
  val units: List[CodegenUnit] = newList()
  if mainOwnIdx >= 0 {
    units.add(unitOf(ownFiles[mainOwnIdx], reachable, true, false, ownTir[mainOwnIdx], ownTyped[mainOwnIdx]))
  }
  var uoi = 0
  while uoi < ownFiles.count {
    if uoi != mainOwnIdx {
      units.add(unitOf(ownFiles[uoi], reachable, not prunedPkg[uoi], prunedPkg[uoi], ownTir[uoi], ownTyped[uoi]))
    }
    uoi = uoi + 1
  }
  var pui = 0
  while pui < used.count {
    units.add(
      match prebuiltUnitOf(used[pui], usedFiles[pui], projInterner[0]) { case Some(u) -> u; case None -> return false }
    )
    pui = pui + 1
  }
  appendBundledUnits(toBundle, reachable, units, tirByPkg, declarationsByPkg(stdBuilds))

  // The packages whose module values run before `main` (D1726): all of a library's, and what the entry package
  // imports, directly or not, of a program's.
  val sourceFiles: List[SourceFile] = newList()
  for f in ownFiles {
    sourceFiles.add(f)
  }
  for f in toBundle {
    sourceFiles.add(f)
  }
  val entryPkg = if mainOwnIdx >= 0 and not libraryBuild {
    dottedPath(ownFiles[mainOwnIdx].packageDecl.path)
  } else {
    ""
  }
  val initOrder = initOrderOfPackages(used, sourceFiles, entryPkg)
  val stdUnitNames: List[String] = newList()
  var sui = ownFiles.count + used.count
  while sui < units.count {
    stdUnitNames.add(units[sui].pkgName)
    sui = sui + 1
  }
  // A standard-library record names every package its source imports: a consumer loads its closure from them.
  val allImports: Map[String, List[String]] = newMap()
  if buildsStdlib {
    for f in ownFiles {
      val names: List[String] = newList()
      for im in f.imports {
        if not im.isExtern {
          names.add(dottedPath(im.path))
        }
      }
      allImports.add(dottedPath(f.packageDecl.path), names)
    }
  }
  // A program or library built against the prebuilt standard library links it, and declares what it defines.
  val linked = if stdlibPackages.count > 0 {
    val base = match link {
      case Some(l) -> l
      case None -> PrebuiltLink(library = "", elsewhere = newList(), archives = newList(), lto = false)
    }
    val elsewhere: List[String] = newList()
    for n in base.elsewhere {
      elsewhere.add(n)
    }
    for p in closure {
      elsewhere.add(p.name)
    }
    val archives: List[String] = newList()
    for a in base.archives {
      archives.add(a)
    }
    if base.library.length == 0 {
      archives.add(Path.join(stdlibDir, if base.lto { nativeStdlibLtoArchive } else { nativeStdlibArchive }))
    }
    Some(
      value = base.copy(
        elsewhere = elsewhere,
        archives = archives,
        loaded = used,
        ifaces = ifaceFiles,
        stdUnits = stdUnitNames
      )
    )
  } else {
    match link {
      case Some(l) -> Some(value = l.copy(ifaces = ifaceFiles, stdUnits = stdUnitNames, stdImports = allImports))
      case None -> None
    }
  }
  if not linkAndEmitNative(units, ownFiles.count, outputPath, triple, optLevel, extraClangFlags, shape, componentPkgs, pluginAbiFingerprint(stdlibFiles), linked, initOrder) {
    return false
  }
  match link {
    case Some(l) -> l.library.length > 0 or l.stdlibDir.length > 0 or writeNativeInterfaces(ifaceFiles, outputPath)
    case None -> writeNativeInterfaces(ifaceFiles, outputPath)
  }
}

/// A single native source through the passes before the type check: the
/// front of `compileToNativeWithFeatures`, which `checkSourceTypesNative`
/// runs too (#8311).
record NativeSourceFrontEnd {
  file: SourceFile
  stdlib: NativeStdlib
  componentPkgs: List[ComponentPkg]
}

// The single-source front end, its diagnostics sent to `sink`.  None after
// an error.
func nativeSourceFrontEnd(
  source: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  defines: in List[String],
  path: in String,
  shape: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  sink: in DiagSink,
): Option[NativeSourceFrontEnd] {
  // Parse + `@cfg` erasure with the `target.native` pseudo-feature
  // (D-N-013); `Lyric.Pipeline` owns the placement (erasure directly
  // after parse, before anything indexes the items).
  val nativeDefines = BD.decodeDefines(defines)
  val noFiles: List[String] = newList()
  val targetOs = nativeTargetOs(triple)
  val osActive = Cfg.withTargetOsFeature(activeFeatures, targetOs)
  val cfgFile = match pipeParseAndEraseTo(sink, source, "native", osActive, declaredFeatures, nativeDefines, path, noFiles) {
    case Some(f) -> f
    case None -> return None
  }
  val componentPkgs: List[ComponentPkg] = newList()
  val noPeers: List[SourceFile] = newList()
  val componentPlugins: Map[String, PluginExpand.PluginPackage] = newMap()
  PluginExpand.collectPluginPackage(cfgFile, componentPlugins)
  val pluginFile = match pluginExpandForComponent(cfgFile, shape, componentPlugins, path, noFiles, sink) {
    case Some(f) -> f
    case None -> return None
  }
  val shimFile = match shimForComponent(pluginFile, shape, componentPkgs, noPeers, sink) {
    case Some(f) -> f
    case None -> return None
  }

  // Pre-typecheck rewrite chain: alias rewrite only.  The native bridge
  // does not expand docs/58 wire/config templates or synthesise
  // `@stubbable` stubs yet — the `false` flags make that gap explicit
  // (docs/59 §9.2 divergence flag) instead of an invisible omission.
  val noWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val noConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  // Config-template declarations become `pub record` twins (docs/58 §3); the
  // collection runs over an alias-rewritten copy, as on the managed targets.
  val shimRewritten = Resolve.canonicalSignatureTypes(shimFile)
  WireExpand.collectWireTemplates(
    shimRewritten.items,
    dottedPath(shimFile.packageDecl.path),
    noWires,
    noConfigs,
    shimRewritten.imports,
    Resolve.perFileImports(shimRewritten)
  )
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  PluginExpand.collectPluginPackage(shimFile, plugins)
  val userFile0 = match pipeExpandAndRewriteForTo(sink, "native", shimFile, noWires, noConfigs, plugins, path, noFiles) {
    case Some(f) -> hoistConfigReaders(
      hoistModuleValInits(resolveConfigFieldAliasesNative(f, newList()))
    )
    case None -> return None
  }

  // Parse the stdlib once: type items for the typecheck,
  // whole files (cfg-erased, alias-rewritten) for bundling.
  val stdlib = parseNativeStdlib(stdlibFiles, targetOs)
  Some(value = NativeSourceFrontEnd(file = userFile0, stdlib = stdlib, componentPkgs = componentPkgs))
}

/// A native project's packages through the passes before the type check, and
/// the packages they are checked against: the front of
/// `compileProjectToNativeWithShape`, which `checkProjectTypesNative` runs
/// too (#8311).
record NativeProjectFrontEnd {
  /// Every package, parsed, erased, expanded, rewritten and alias-resolved,
  /// parallel to the build's `packages`.
  ownFiles: List[SourceFile]
  /// The type checker's scope: the standard library and every package.
  importedPkgs: List[ImportedPackage]
  stdlib: NativeStdlib
  componentPkgs: List[ComponentPkg]
  /// The prebuilt packages' declarations (docs/76 N-P1), parallel to the loaded packages.
  prebuiltFiles: List[SourceFile] = newList()
  /// The interfaces of the prebuilt packages, registered for the checker's defaults and the carried bodies.
  depDefaults: TirBuild.DepDefaults
  /// Each own package as written and alias-resolved, before wire expansion, parallel to `ownFiles`: its
  /// interface records the `pub` templates from it (format 15).
  templateFiles: List[SourceFile] = newList()
}

/// The `pub` aspect templates a `from`-instance can name (#3414, #10445): those
/// of every source file of the build (native compiles dependencies from source)
/// and those the interfaces of prebuilt libraries carry.
func nativeAspectTemplates(
  files: in List[SourceFile], depDefaults: in TirBuild.DepDefaults
): Map[String, Weaver.CollectedTemplate] {
  val templates: Map[String, Weaver.CollectedTemplate] = newMap()
  for f in files {
    pipeCollectFileTemplates(f, templates)
  }
  pipeCollectRestoredTemplates(depDefaults, templates)
  templates
}

// The project front end, its diagnostics sent to `sink`.  None after an error.
func nativeProjectFrontEnd(
  packages: in List[NativeSourcePackage],
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  shape: in String,
  sink: in DiagSink,
  prebuilt: in List[PrebuiltPackage] = newList(),
  // The package being built to its own archive: it gets a function for every default method of its exported
  // interfaces, since it cannot know which a consumer inherits.
  libraryRoot: in String = "",
): Option[NativeProjectFrontEnd] {
  if packages.count == 0 {
    if sink.collect {
      sink.located.add(
        DiagUtil.LocatedDiagnostic(
          path = "",
          diagnostic = errorDiagnostic("N0005", "native project build received no packages", pointSpan(initialPosition()))
        )
      )
    } else {
      Console.error("error[N0005]: native project build received no packages")
    }
    return None
  }

  val noFeatures: List[String] = newList()
  // Layer the manifest's `[package].version` in as the well-known `version`
  // define's fallback (#6821), matching
  // `Msil.Bridge.compileProjectToMsilWithRestoredAndVersion`'s identical
  // `BD.decodeDefines(BD.withWellKnownDefines(packageVersion, defines))`
  // call — an explicit `--define version=…` (already present in `defines`)
  // still wins, since `withWellKnownDefines` prepends the fallback and
  // `decodeDefines` is last-wins.
  val nativeDefines = BD.decodeDefines(BD.withWellKnownDefines(packageVersion, defines))

  // Parse + `@cfg` erasure for every own package (per-package repeat of the
  // single-source path's first pipeline stage) — threading the real
  // `activeFeatures`/`declaredFeatures` (#6818), matching
  // `Msil.Bridge.compileProjectToMsilWithRestoredAndVersion`'s identical
  // call.  Own packages get the caller's real feature set; the bundled
  // stdlib closure below still erases against `noFeatures` (a stdlib
  // package's own `@cfg(feature = ...)` items are never user-feature-gated
  // on any target, same as the single-source path).
  val cfgFiles: List[SourceFile] = newList()
  val componentPkgs: List[ComponentPkg] = newList()
  // #6824 item 1: every own package's diagnostics name the file they are in
  // (its `paths`), parity with the MSIL/JVM project bridges.
  val targetOs = nativeTargetOs(triple)
  var ppi = 0
  while ppi < packages.count {
    val pkgActive = Cfg.withTargetOsFeature(
      match packages[ppi].features { case Some(pf) -> pf.active; case None -> activeFeatures },
      targetOs
    )
    val pkgDeclared = match packages[ppi].features { case Some(pf) -> pf.declared; case None -> declaredFeatures }
    val ppkg = packages[ppi]
    val cfgFile = match pipeParsePackageTo(sink, pipeHeldPackageName(ppkg.name, ppkg.sources.count, ppkg.nameFromManifest), ppkg.sources, ppkg.paths, "native", pkgActive, pkgDeclared, nativeDefines, nativePkgLabelAt(packages, ppi)) {
      case Some(f) -> f
      case None -> return None
    }
    cfgFiles.add(cfgFile)
    ppi = ppi + 1
  }
  // Dot-named functions declared through an imported alias carry the
  // aliased type's name before anything indexes the packages (#8217).
  val canonicalCfg = canonicalAliasDotNamedAll(cfgFiles)
  var cci = 0
  while cci < canonicalCfg.count {
    cfgFiles[cci] = canonicalCfg[cci]
    cci = cci + 1
  }
  // B0020 (D1460, D1479): packages of the project that import each other are an error, before any package is checked, on a build and on a type check alike.
  if not pipeCheckPackageCycles(sink, cfgFiles) {
    return None
  }
  // A component build expands its `@plugin` package into exports and host
  // imports first, against every source package (docs/69 §9.3).
  val componentPlugins: Map[String, PluginExpand.PluginPackage] = newMap()
  for pf in cfgFiles {
    PluginExpand.collectPluginPackage(pf, componentPlugins)
  }
  // The component shims of one package may name another package's `pub` types, so
  // they are generated once every own package is parsed (docs/35 W4, cross-package
  // types).  Other shapes pass the files through.
  val parsedPeers: List[SourceFile] = newList()
  var cpi = 0
  while cpi < cfgFiles.count {
    val pf = match pluginExpandForComponent(cfgFiles[cpi], shape, componentPlugins, nativePkgLabelAt(packages, cpi), nativePkgFilesAt(packages, cpi), sink) {
      case Some(f) -> f
      case None -> return None
    }
    parsedPeers.add(pf)
    cpi = cpi + 1
  }
  // A component's export shims may name a prebuilt library's public types, which only its interface declares.
  val shimPeers: List[SourceFile] = newList()
  for pf in parsedPeers {
    shimPeers.add(pf)
  }
  if parseShapeSpec(shape).base == "component" {
    val noExternNames: Map[String, String] = newMap()
    for p in prebuilt {
      match prebuiltSourceFile(p, noExternNames) {
        case Ok(f) -> shimPeers.add(f)
        case Err(why) -> {
          Console.error(why)
          return None
        }
      }
    }
  }
  var shi = 0
  while shi < parsedPeers.count {
    val shimFile = match shimForComponent(parsedPeers[shi], shape, componentPkgs, shimPeers, sink) {
      case Some(f) -> f
      case None -> return None
    }
    cfgFiles[shi] = shimFile
    shi = shi + 1
  }

  // Pre-typecheck rewrite chain: alias rewrite and config-template expansion
  // (a `pub config` template declares a `pub record` twin, docs/58 §3), matching
  // the single-source path. The native bridge does not synthesise `@stubbable`
  // stubs yet (docs/59 §9.2 divergence flag). Templates are collected from every
  // own package, dependencies included (native compiles them from source), over
  // alias-rewritten copies as on the managed targets.
  val noWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val noConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  // D207: every source package, for cross-package plugin references.
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  var wti = 0
  while wti < cfgFiles.count {
    PluginExpand.collectPluginPackage(cfgFiles[wti], plugins)
    val wtRewritten = Resolve.canonicalSignatureTypes(cfgFiles[wti])
    WireExpand.collectWireTemplates(
      wtRewritten.items,
      dottedPath(cfgFiles[wti].packageDecl.path),
      noWires,
      noConfigs,
      wtRewritten.imports,
      Resolve.perFileImports(wtRewritten),
      nativePkgFilesAt(packages, wti)
    )
    wti = wti + 1
  }
  val ownFiles0: List[SourceFile] = newList()
  val templateFiles: List[SourceFile] = newList()
  // Parse the stdlib once (identical to the single-source path).
  val stdlib = parseNativeStdlib(stdlibFiles, targetOs)
  val depDefaults = pipeNewDepDefaults()
  for p in prebuilt {
    TirBuild.registerInterface(depDefaults, p.name, p.bytes)
  }
  // A prebuilt library's `pub wire` and `pub config` templates come from its interface.
  for t in pipeRestoredTemplates(depDefaults) {
    val one: List[Item] = newList()
    one.add(t.item)
    WireExpand.collectWireTemplates(one, t.pkg, noWires, noConfigs, t.imports)
  }
  val prebuiltExterns: Map[String, String] = if prebuilt.count > 0 {
    pipeInterfaceExternNames(depDefaults, stdlib.importedPkgs)
  } else {
    newMap()
  }
  val prebuiltFiles: List[SourceFile] = newList()
  for p in prebuilt {
    match prebuiltSourceFile(p, prebuiltExterns) {
      case Ok(f) -> prebuiltFiles.add(f)
      case Err(why) -> {
        Console.error(why)
        return None
      }
    }
  }
  // A source dependency of a prebuilt library stands in for the archive it was compiled against, which defines every
  // default method of its exported interfaces.
  val sourceDeps = dependenciesOfPrebuilt(prebuilt)
  if libraryRoot.length > 0 or sourceDeps.count > 0 {
    var lri = 0
    while lri < cfgFiles.count {
      val name = dottedPath(cfgFiles[lri].packageDecl.path)
      if libraryRoot == everyPackage or name == libraryRoot or sourceDeps.containsKey(name) {
        cfgFiles[lri] = ImplDefaults.declareAllDefaultFns(cfgFiles[lri])
      }
      lri = lri + 1
    }
  }
  // A default method of another package's interface that an impl omits becomes a member of the impl that calls the
  // default's own function in its declaring package (#9451): native has no default interface methods.  A prebuilt
  // package takes part as a peer only: its archive already has its default functions.
  val declarations: List[SourceFile] = newList()
  for f in cfgFiles {
    declarations.add(f)
  }
  for f in prebuiltFiles {
    declarations.add(f)
  }
  for sn in mapKeys(stdlib.byPkg) {
    match mapGet(stdlib.byPkg, sn) {
      case Some(f) -> declarations.add(f)
      case None -> ()
    }
  }
  var pfi = 0
  while pfi < prebuiltFiles.count {
    prebuiltFiles[pfi] = completePrebuiltImpls(prebuilt[pfi], prebuiltFiles[pfi], declarations)
    pfi = pfi + 1
  }
  val peers: List[SourceFile] = newList()
  for f in cfgFiles {
    peers.add(f)
  }
  for f in prebuiltFiles {
    val ifaceItems: List[Item] = newList()
    for it in f.items {
      match it.kind {
        case IInterface(_) -> ifaceItems.add(it)
        case _ -> ()
      }
    }
    peers.add(f.copy(items = ifaceItems))
  }
  val crossPeers = ImplDefaults.inheritCrossPackageDefaults(peers)
  val crossFiles: List[SourceFile] = newList()
  var cfi = 0
  while cfi < cfgFiles.count {
    crossFiles.add(crossPeers[cfi])
    cfi = cfi + 1
  }
  var owi = 0
  while owi < crossFiles.count {
    // #6824 item 3: same label/files attribution as the parse phase above
    // for this package's wire/config-template and impl-default-inheritance
    // diagnostics (`packages` is 1:1 by index with
    // `cfgFiles` — no filtering happens between the two loops).
    val f0 = match pipeExpandAndRewriteForTo(sink, "native", crossFiles[owi], noWires, noConfigs, plugins, nativePkgLabelAt(packages, owi), nativePkgFilesAt(packages, owi)) {
      case Some(f) -> f
      case None -> return None
    }
    templateFiles.add(Resolve.canonicalSignatureTypes(crossFiles[owi]))
    ownFiles0.add(hoistConfigReaders(hoistModuleValInits(resolveConfigFieldAliasesNative(f0, cfgFiles))))
    owi = owi + 1
  }

  val importedPkgs: List[ImportedPackage] = newList()
  for ip in stdlib.importedPkgs {
    importedPkgs.add(ip)
  }
  val stdlibByPkg = stdlib.byPkg
  // Every own package also contributes its cross-package items to the SAME
  // `importedPkgs` pool every OTHER own package (and itself) type-checks
  // against — mirroring `Jvm.Bridge.compileProjectToJarBundledWithRestored`'s
  // #6024 fix, which found that excluding a project's own entry package from
  // its sibling-visible surface broke same-manifest import cycles (a kernel
  // package importing back the package that imports it).  Including a
  // package's own items in its own `importedPkgs` is harmless: the type
  // checker resolves `Pkg.Type` references identically whether the name came
  // from the file's own declarations or a same-named `ImportedPackage` entry.
  var oipi = 0
  while oipi < ownFiles0.count {
    val f = ownFiles0[oipi]
    val pkgItems: List[Item] = newList()
    var ii = 0
    while ii < f.items.count {
      // #6580/#4900: these are the user's own project's sibling packages,
      // so `internal` items must be visible too — matches the MSIL/JVM
      // bridges' `pipeIsCrossPackageItemProject` for the identical
      // own-project-sibling shape (stdlib above stays pub-only).
      if pipeIsCrossPackageItemProject(f.items[ii]) {
        pkgItems.add(f.items[ii])
      }
      ii = ii + 1
    }
    val pn = dottedPath(f.packageDecl.path)
    importedPkgs.add(
      ImportedPackage(
        name = pn,
        items = pkgItems,
        imports = collectImportNames(f.imports),
        wholeImports = collectWholeImportNames(f.imports),
        importDecls = f.imports,
        reexports = collectReexportNames(f.imports)
      )
    )
    oipi = oipi + 1
  }
  var pbi = 0
  while pbi < prebuilt.count {
    val p = prebuilt[pbi]
    val deps = p.buildRecord.imports
    importedPkgs.add(
      ImportedPackage(
        name = p.name,
        stdlib = isStdlibPackageName(p.name),
        items = pipeCrossPackageItemsOf(pipeInterfaceItems(depDefaults, prebuiltExterns, p.name)),
        imports = deps,
        wholeImports = deps,
        reexports = p.dep.iface.reexports
      )
    )
    pbi = pbi + 1
  }
  Some(
    value = NativeProjectFrontEnd(
      ownFiles = ownFiles0,
      importedPkgs = importedPkgs,
      stdlib = stdlib,
      componentPkgs = componentPkgs,
      prebuiltFiles = prebuiltFiles,
      depDefaults = depDefaults,
      templateFiles = templateFiles
    )
  )
}

// The middle-end options a native build checks and lowers a package with:
// the build's, and `checkSourceTypesNative`'s and `checkProjectTypesNative`'s
// for the passes up to the mode check.
func nativeMiddleEndOptions(
  pkgLabel: in String,
  files: in List[String],
  checkedOut: in List[SourceFile],
  recvClassesOut: in Map[String, String],
  genericItemsOut: in List[Item],
  foreignRecordsOut: in List[ForeignValueRecord],
  ioForbiddenReason: in String,
  contractsEnabled: in Bool,
  buildInterface: in Bool = false,
  ifaceOut: in List[IfaceBuild.IfaceOutcome] = newList(),
  calleesOut: in Map[String, String] = newMap(),
  wantTir: in Bool = false,
  tirOut: in List[TirBuild.PackageBuild] = newList(),
  depDefaults: in TirBuild.DepDefaults = pipeNewDepDefaults(),
  sharedInterner: in List[DefPathInterner] = newList(),
  rangeSubjectsOut: in Map[String, String] = newMap(),
  proofs: in Option[PackageProofs] = None,
  templateFile: in Option[SourceFile] = None,
  skipModeCheck: in Bool = false,
): MiddleEndOptions {
  // #7198, audited in #7201: see `compileToNativeWithFeatures`.
  val afterWeave: List[(SourceFile) -> SourceFile] = newList()
  afterWeave.add({ f: SourceFile -> hoistAspectConfigReaders(f) })
  MiddleEndOptions(
    afterWeave = afterWeave,
    genericInterfaces = true,
    wantTir = wantTir,
    tirOut = tirOut,
    sharedInterner = sharedInterner,
    tcFatal = true,
    tcReport = false,
    pkgLabel = pkgLabel,
    filePaths = files,
    awaitInTryIsHazard = true,
    bindListLiteralTypes = true,
    awaitAsyncCalls = false,
    contractsEnabled = contractsEnabled,
    checkedSourceOut = checkedOut,
    memberRecvClassesOut = recvClassesOut,
    calleeSitesOut = calleesOut,
    rangeSubjectsOut = rangeSubjectsOut,
    genericItemsOut = genericItemsOut,
    foreignValueRecordsOut = foreignRecordsOut,
    ioForbiddenReason = ioForbiddenReason,
    nativeIntrinsics = true,
    buildInterface = buildInterface,
    templateFile = templateFile,
    skipModeCheck = skipModeCheck,
    interfaceTargets = nativeInterfaceTarget(),
    interfaceOut = ifaceOut,
    depDefaults = depDefaults,
    proofs = proofs
  )
}

func nativeInterfaceTarget(): List[String] {
  val ts: List[String] = newList()
  ts.add("native")
  ts
}

/// One own library package's built interface (docs/70 §9.6), written as
/// `<Pkg>.lyri` beside the native output once the build links.
record NativeInterfaceFile {
  pkg: String
  bytes: slice[Byte]
}

/// Writes each package's `<Pkg>.lyri` into the directory of `outputPath`.
func writeNativeInterfaces(files: in List[NativeInterfaceFile], outputPath: in String): Bool {
  val dir = Path.dirname(outputPath)
  for f in files {
    val dest = Path.join(dir, f.pkg + ".lyri")
    match File.writeBytes(dest, f.bytes) {
      case Ok(_) -> ()
      case Err(e) -> {
        Console.error("error[N0027]: cannot write " + dest + ": " + IOError.message(e))
        return false
      }
    }
  }
  true
}

// The passes up to the mode check on `file`, as a native build runs them, into
// `sink`.
func nativeCheckFront(
  file: in SourceFile,
  importedPkgs: in List[ImportedPackage],
  label: in String,
  files: in List[String],
  ioForbiddenReason: in String,
  sink: in DiagSink,
): Unit {
  val opts = nativeMiddleEndOptions(label, files, newList(), newMap(), newList(), newList(), ioForbiddenReason, true)
  val _ = pipeCheckFront(file, importedPkgs, opts, sink)
}

/// What a native build of the single source `source` (for the host when
/// `triple` is "") rejects it for, up to and including the mode check,
/// without compiling anything (`lyric prove --target native`, #8311): every
/// diagnostic of the build's own front end (`nativeSourceFrontEnd`: `@cfg`
/// erasure by `target_os` too, the native standard library prepared as the
/// build prepares it), of the passes up to the mode check with the build's
/// options, attributed to `path` and never printed.
/// The arguments are `compileToNativeWithFeatures`'s, for an ordinary
/// binary.  The bundled standard-library packages are the compiler's, so
/// they are not checked here.
pub func checkSourceTypesNative(
  source: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  defines: in List[String],
  path: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
): List[DiagUtil.LocatedDiagnostic] {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val sink = collectDiagnostics(located)
  match nativeSourceFrontEnd(source, stdlibFiles, triple, defines, path, "", activeFeatures, declaredFeatures, sink) {
    case Some(fe) -> {
      val noFiles: List[String] = newList()
      nativeCheckFront(fe.file, fe.stdlib.importedPkgs, path, noFiles, "", sink)
    }
    case None -> ()
  }
  located
}

/// `checkSourceTypesNative` for a project: what a native build of `packages`
/// rejects them for, up to and including the mode check, every package
/// checked.  The arguments are `compileProjectToNativeWithShape`'s, for an
/// ordinary binary.
pub func checkProjectTypesNative(
  packages: in List[NativeSourcePackage],
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
): List[DiagUtil.LocatedDiagnostic] {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val sink = collectDiagnostics(located)
  match nativeProjectFrontEnd(packages, stdlibFiles, triple, defines, activeFeatures, declaredFeatures, packageVersion, "", sink) {
    case Some(fe) -> {
      var i = 0
      while i < fe.ownFiles.count {
        nativeCheckFront(
          fe.ownFiles[i],
          fe.importedPkgs,
          nativePkgLabelAt(packages, i),
          nativePkgFilesAt(packages, i),
          if i < packages.count { packages[i].ioForbiddenReason } else { "" },
          sink
        )
        i = i + 1
      }
    }
    case None -> ()
  }
  located
}

/// `config { }` blocks on native (docs/25, #7435), in two steps around the type check.  A field is
/// a module-level `val` named `Block.field` -- the key a `Block.field` read resolves to -- that
/// holds the call of a function reading it through a `Std.ConfigHost` reader.  Native stores a
/// `val` with a call initializer in a static global that start-up code fills in before `main`
/// (`Lyric.LlvmCodegen.loadModuleGlobal`), so the environment is read once, as on dotnet and the
/// JVM, and a missing, malformed or out-of-range value stops startup with exit 78 inside the
/// runtime.
///
/// `hoistConfigReaders` runs BEFORE the check and adds each field's reader function (and
/// `import Std.ConfigHost`, so the reader joins the bundled stdlib closure): the check types it and
/// the TIR builder builds its body like any other function, so the lowering from TIR needs no AST
/// path for it.  The block itself stays for the check to validate (G0009, G0010, G0013).
func hoistConfigReaders(file: in SourceFile): SourceFile {
  var hasConfig = false
  var hasAspectConfig = false
  for it in file.items {
    match it.kind {
      case IConfig(decl) -> if decl.fields.count > 0 { hasConfig = true }
      // The weave adds the aspect's block after this pass (`hoistAspectConfigReaders`); its import is needed now.
      case IAspect(a) -> if a.config.count > 0 or a.from.isSome() { hasAspectConfig = true }
      case _ -> ()
    }
  }
  if not hasConfig and not hasAspectConfig {
    return file
  }
  hoistReaderFuncs(file, false)
}

/// The readers of the `config` blocks the weave adds for aspects (docs/26 section 8), added after the weave.
func hoistAspectConfigReaders(file: in SourceFile): SourceFile {
  hoistReaderFuncs(file, true)
}

// The file with a reader function for each field of each `config` block (only the aspects' blocks when
// `aspectsOnly`), and `import Std.ConfigHost`.
func hoistReaderFuncs(file: in SourceFile, aspectsOnly: in Bool): SourceFile {
  val pkgName = dottedPath(file.packageDecl.path)
  val items: List[Item] = newList()
  for it in file.items {
    items.add(it)
  }
  for it in file.items {
    match it.kind {
      case IConfig(decl) -> if not aspectsOnly or decl.name.startsWith(Meta.aspectConfigBlockName("")) {
        for cf in decl.fields {
          val ty = configFieldBaseType(cf.ty)
          items.add(mvInitFuncItem(decl.name + "." + cf.name, ty, configReaderCall(decl.name, cf, pkgName), cf.span))
        }
      }
      case _ -> ()
    }
  }
  val imports: List[ImportDecl] = newList()
  var hasHost = false
  for im in file.imports {
    if dottedPath(im.path) == "Std.ConfigHost" {
      hasHost = true
    }
    imports.add(im)
  }
  if not hasHost {
    val segs: List[String] = newList()
    segs.add("Std")
    segs.add("ConfigHost")
    val noSelector: Option[ImportSelector] = None
    val noAlias: Option[String] = None
    imports.add(
      ImportDecl(
        path = ModulePath(segments = segs, span = file.span),
        selector = noSelector,
        asAlias = noAlias,
        isPubUse = false,
        isExtern = false,
        span = file.span
      )
    )
  }
  file.copy(imports = imports, items = items)
}

/// The second step, AFTER the check: each field of a `config` block becomes the module-level `val
/// Block.field` holding the call of the reader function `hoistConfigReaders` added.
func lowerConfigBlocksNative(file: in SourceFile): SourceFile {
  var hasConfig = false
  for it in file.items {
    match it.kind {
      case IConfig(decl) -> if decl.fields.count > 0 { hasConfig = true }
      case _ -> ()
    }
  }
  if not hasConfig {
    return file
  }
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IConfig(decl) -> {
        for cf in decl.fields {
          val valName = decl.name + "." + cf.name
          items.add(configFieldValItem(it, valName, configFieldBaseType(cf.ty), mvInitCallExpr(valName, cf.span), cf))
        }
      }
      case _ -> items.add(it)
    }
  }
  file.copy(items = items)
}

/// `LYRIC_CONFIG_<PKG>_<BLOCK>_<FIELD>`, as the dotnet and JVM lowerings derive it.
func nativeConfigEnvVarName(pkgName: in String, blockName: in String, fieldName: in String): String {
  Meta.configEnvVarName(pkgName, blockName, fieldName)
}

func configLitExpr(lit: in Literal, sp: in Span): Expr {
  Expr(kind = ELiteral(lit = lit), span = sp)
}

func configStringArg(text: in String, sp: in Span): CallArg {
  CAPositional(expr = configLitExpr(LString(text = text), sp))
}

func configIntArg(v: in Long, sp: in Span): CallArg {
  CAPositional(expr = configLitExpr(LInt(value = v, suffix = NoIntSuffix, raw = ""), sp))
}

func configFlagArg(on: in Bool, sp: in Span): CallArg {
  configIntArg(if on { 1i64 } else { 0i64 }, sp)
}

func configFloatArg(v: in Double, is32: in Bool, sp: in Span): CallArg {
  val sfx = if is32 { F32 } else { F64 }
  CAPositional(expr = configLitExpr(LFloat(value = v, suffix = sfx, raw = ""), sp))
}

/// The last segment of a config field's declared type name (`Int` for both
/// `Int` and `Int range 1 ..= 5`).
func configFieldTypeName(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> if path.segments.count > 0 { path.segments[path.segments.count - 1] } else { "" }
    case TRefined(path, _) -> if path.segments.count > 0 { path.segments[path.segments.count - 1] } else { "" }
    case _ -> ""
  }
}

func configFieldBaseType(te: in TypeExpr): TypeExpr {
  match te.kind {
    case TRefined(path, _) -> TypeExpr(kind = TRef(path = path), span = te.span)
    case _ -> te
  }
}

/// The text a G0004 message gives for a range: `[lo, hi]`, `[lo, hi)`,
/// `(at least lo)` or `(at most hi)`; bounds print as the dotnet and JVM
/// lowerings print them.
func configBoundText(b: in LiteralBound): String {
  if b.isFloat {
    b.d.toString()
  } else {
    b.l.toString()
  }
}

record ConfigRangeInfo {
  hasMin: Bool
  hasMax: Bool
  upperExclusive: Bool
  lo: LiteralBound
  hi: LiteralBound
  desc: String
}

func configFieldRange(te: in TypeExpr): ConfigRangeInfo {
  val zero = LiteralBound(ok = true, isFloat = false, l = 0i64, d = 0.0)
  match te.kind {
    case TRefined(_, rb) -> {
      match rb {
        case RBClosed(loE, hiE) -> {
          val lo = foldLiteralBound(loE)
          val hi = foldLiteralBound(hiE)
          ConfigRangeInfo(
            hasMin = true,
            hasMax = true,
            upperExclusive = false,
            lo = lo,
            hi = hi,
            desc = "[" + configBoundText(lo) + ", " + configBoundText(hi) + "]"
          )
        }
        case RBHalfOpen(loE, hiE, _) -> {
          val lo = foldLiteralBound(loE)
          val hi = foldLiteralBound(hiE)
          ConfigRangeInfo(
            hasMin = true,
            hasMax = true,
            upperExclusive = true,
            lo = lo,
            hi = hi,
            desc = "[" + configBoundText(lo) + ", " + configBoundText(hi) + ")"
          )
        }
        case RBLowerOpen(hiE) -> {
          val hi = foldLiteralBound(hiE)
          ConfigRangeInfo(
            hasMin = false,
            hasMax = true,
            upperExclusive = false,
            lo = zero,
            hi = hi,
            desc = "(at most " + configBoundText(hi) + ")"
          )
        }
        case RBUpperOpen(loE) -> {
          val lo = foldLiteralBound(loE)
          ConfigRangeInfo(
            hasMin = true,
            hasMax = false,
            upperExclusive = false,
            lo = lo,
            hi = zero,
            desc = "(at least " + configBoundText(lo) + ")"
          )
        }
      }
    }
    case _ -> ConfigRangeInfo(hasMin = false, hasMax = false, upperExclusive = false, lo = zero, hi = zero, desc = "")
  }
}

/// The `Std.ConfigHost.readT(...)` call that reads one field of a config block.
func configReaderCall(blockName: in String, cf: in ConfigField, pkgName: in String): Expr {
  val sp = cf.span
  val typeName = configFieldTypeName(cf.ty)
  val rng = configFieldRange(cf.ty)
  val hasDefault = match cf.default { case Some(_) -> true; case None -> false }
  val dflt: LiteralBound = match cf.default {
    case Some(e) -> foldLiteralBound(e)
    case None -> LiteralBound(ok = true, isFloat = false, l = 0i64, d = 0.0)
  }
  val args: List[CallArg] = newList()
  args.add(configStringArg(nativeConfigEnvVarName(pkgName, blockName, cf.name), sp))
  args.add(configStringArg(blockName + "." + cf.name, sp))
  val reader = match typeName {
    case "Bool" -> {
      val dv = match cf.default {
        case Some(e) -> match e.kind {
          case ELiteral(lit) -> match lit { case LBool(b) -> b; case _ -> false }
          case _ -> false
        }
        case None -> false
      }
      args.add(configFlagArg(hasDefault, sp))
      args.add(configFlagArg(dv, sp))
      "readBool"
    }
    case "String" -> {
      val dv = match cf.default {
        case Some(e) -> match e.kind {
          case ELiteral(lit) -> match lit {
            case LString(t) -> t
            case LTripleString(t) -> t
            case LRawString(t) -> t
            case _ -> ""
          }
          case _ -> ""
        }
        case None -> ""
      }
      args.add(configFlagArg(hasDefault, sp))
      args.add(configStringArg(dv, sp))
      "readString"
    }
    case "Int" -> {
      args.add(configStringArg(rng.desc, sp))
      args.add(configFlagArg(hasDefault, sp))
      args.add(configIntArg(dflt.l, sp))
      args.add(configFlagArg(rng.hasMin, sp))
      args.add(configIntArg(rng.lo.l, sp))
      args.add(configFlagArg(rng.hasMax, sp))
      args.add(configIntArg(rng.hi.l, sp))
      args.add(configFlagArg(rng.upperExclusive, sp))
      "readInt"
    }
    case "Long" -> {
      args.add(configStringArg(rng.desc, sp))
      args.add(configFlagArg(hasDefault, sp))
      args.add(configIntArg(dflt.l, sp))
      args.add(configFlagArg(rng.hasMin, sp))
      args.add(configIntArg(rng.lo.l, sp))
      args.add(configFlagArg(rng.hasMax, sp))
      args.add(configIntArg(rng.hi.l, sp))
      args.add(configFlagArg(rng.upperExclusive, sp))
      "readLong"
    }
    case "Float" -> {
      args.add(configStringArg(rng.desc, sp))
      args.add(configFlagArg(hasDefault, sp))
      args.add(configFloatArg(dflt.f32, true, sp))
      args.add(configFlagArg(rng.hasMin, sp))
      args.add(configFloatArg(rng.lo.f32, true, sp))
      args.add(configFlagArg(rng.hasMax, sp))
      args.add(configFloatArg(rng.hi.f32, true, sp))
      args.add(configFlagArg(rng.upperExclusive, sp))
      "readFloat"
    }
    case "Double" -> {
      args.add(configStringArg(rng.desc, sp))
      args.add(configFlagArg(hasDefault, sp))
      args.add(configFloatArg(if dflt.isFloat { dflt.d } else { dflt.l.toDouble() }, false, sp))
      args.add(configFlagArg(rng.hasMin, sp))
      args.add(configFloatArg(if rng.lo.isFloat { rng.lo.d } else { rng.lo.l.toDouble() }, false, sp))
      args.add(configFlagArg(rng.hasMax, sp))
      args.add(configFloatArg(if rng.hi.isFloat { rng.hi.d } else { rng.hi.l.toDouble() }, false, sp))
      args.add(configFlagArg(rng.upperExclusive, sp))
      "readDouble"
    }
    case _ -> panic(
      "Lyric.LlvmBridge: config field '" + blockName + "." + cf.name + "' has type '" + typeName +
        "', which the type checker (G0009) should have rejected"
    )
  }
  val calleeSegs: List[String] = newList()
  calleeSegs.add("Std")
  calleeSegs.add("ConfigHost")
  calleeSegs.add(reader)
  val callee = Expr(kind = EPath(path = ModulePath(segments = calleeSegs, span = sp)), span = sp)
  Expr(kind = ECall(fn = callee, args = args), span = sp)
}

/// The module-level `val Block.field: T = <init>` item for one config field.
func configFieldValItem(
  blockItem: in Item, valName: in String, ty: in TypeExpr, init: in Expr, cf: in ConfigField
): Item {
  val sp = cf.span
  val noInner: Option[Pattern] = None
  val pat = Pattern(kind = PBinding(name = valName, inner = noInner), span = sp)
  val decl = ValDecl(pattern = pat, ty = Some(value = ty), init = init, span = sp)
  Item(
    docComments = cf.docComments,
    annotations = blockItem.annotations,
    visibility = None,
    kind = IVal(decl = decl),
    span = sp
  )
}

/// A package's type and `extern func` declarations (docs/70 §8), which monomorphisation's output does not hold.
record NativeDeclarations {
  types: List[Tir.TTypeDecl]
  externFuncs: List[Tir.TExternFuncDecl]
  /// The package's functions and `impl` blocks as written, before monomorphisation drops the generic ones.
  funcs: List[Tir.TFnDecl] = newList()
  impls: List[Tir.TImplDecl] = newList()
  /// A prebuilt package's function signatures, module value types and `impl` blocks, from its interface.
  ifaceFuncs: List[Tir.TMemberDecl] = newList()
  ifaceValues: List[NValueType] = newList()
  ifaceImpls: List[NImplSig] = newList()
}

func declarationsOfBuild(pb: in TirBuild.PackageBuild): NativeDeclarations {
  NativeDeclarations(types = pb.pkg.types, externFuncs = pb.pkg.externFuncs, funcs = pb.pkg.funcs, impls = pb.pkg.impls)
}

/// The declarations of each build, by package name.
func declarationsByPkg(builds: in List[TirBuild.PackageBuild]): Map[String, NativeDeclarations] {
  val res: Map[String, NativeDeclarations] = newMap()
  for pb in builds {
    res[pb.pkg.name] = declarationsOfBuild(pb)
  }
  res
}

// Appends one `CodegenUnit` per bundled (stdlib) package in `toBundle` whose
// reachable slice is non-empty, mutating `units` in place. A unit with no
// reachable functions still contributes its type declarations (e.g.
// Std.Core's Result/Option are referenced by other packages' signatures
// without any Std.Core call). Shared by the single-source and multi-package
// native entry points (#6817).
func appendBundledUnits(
  toBundle: in List[SourceFile],
  reachable: in Map[String, Bool],
  units: in List[CodegenUnit],
  tirByPkg: in Map[String, List[LlvmTir.TirUnitInput]],
  typedByPkg: in Map[String, NativeDeclarations],
): Unit {
  var bi = 0
  while bi < toBundle.count {
    val tir: List[LlvmTir.TirUnitInput] = match mapGet(tirByPkg, dottedPath(toBundle[bi].packageDecl.path)) {
      case Some(t) -> t
      case None -> newList()
    }
    val typed = mapGet(typedByPkg, dottedPath(toBundle[bi].packageDecl.path))
    val u = unitOf(toBundle[bi], reachable, false, false, tir, typed)
    if u.fns.count > 0 or u.externs.count > 0 or u.records.count > 0 or u.unions.count > 0 or u.enums.count > 0 or u.distincts.count > 0 or u.interfaces.count > 0 {
      units.add(u)
    }
    bi = bi + 1
  }
}

/// The TIR of a bundled stdlib package for the `--via-tir` census: the package is checked
/// against its import closure with numbered nodes and built, and its functions that TIR covers
/// are lowered from it instead of from the AST.  Empty when the package does not check or build
/// (a reachable function of such a package then fails the build with N0007, `nativeLoweringFailure`; the
/// census does not report the package, so a package missing from the bundled line is the place to look).
func bundledTirOf(
  pkg: in String,
  f: in SourceFile,
  stdlib: in NativeStdlib,
  interner: in DefPathInterner,
  expandedOut: in List[SourceFile],
): Option[TirBuild.PackageBuild] {
  val closure = stdlibImportClosure(pkg, stdlib)
  // The checker shows an importer the `internal` items of the other stdlib packages when it finds the importer's own
  // entry, flagged as stdlib, in the list it is given (`importerIsStdlibPackage`); the closure leaves the package
  // out, so a stdlib package calling another's `internal` function (`Tls.Identity.rawHandle`) would not resolve.
  val visible: List[ImportedPackage] = newList()
  for ip in closure {
    visible.add(ip)
  }
  for ip in stdlib.importedPkgs {
    if ip.name == pkg {
      visible.add(ip)
    }
  }
  // `formatN` builds as a call of `Std.String.formatArgs` (D885), as the AST pipeline rewrites it, which links
  // `Std.String` in without an `import`; so the builder must see it, with what it imports, or the built-in survives
  // into TIR and native cannot lower it.
  if pkg != "Std.String" and pipeUsesFormatBuiltin(f) {
    val before: Map[String, Bool] = newMap()
    for ip in visible {
      before.add(ip.name, true)
    }
    if not before.containsKey("Std.String") {
      val needed = stdlibImportClosure("Std.String", stdlib)
      for ip in stdlib.importedPkgs {
        if ip.name == "Std.String" {
          needed.add(ip)
        }
      }
      for ip in needed {
        if ip.name != pkg and not before.containsKey(ip.name) {
          visible.add(ip)
        }
      }
    }
  }
  val noResolvers: List[ExternIterResolver] = newList()
  pipeBundledPackageTir(
    pkg,
    f,
    visible,
    interner,
    BundledTirOptions(
      nativeIntrinsics = true,
      stringSurface = SMSUnchecked,
      bindListLiteralTypes = true,
      externIterResolver = noResolvers,
      depDefaults = TirBuild.newDepDefaults(),
      trace = LlvmTir.tirTraceRequested(),
      traceLabel = "native via-TIR"
    ),
    expandedOut
  )
}

/// Add to `reachable`, and return, what the typed IR's bodies call that the AST walk cannot see: the calls contract
/// lowering adds (invariant boundary checkers, clauses an `impl` method inherits from its interface) and the standard
/// library calls of the structural renderers (`__lyric_str_*`, D1093), which have no AST body.  A function or
/// `impl` method is read when it is reachable; an `impl` method of a `fullPkgs` package is always lowered.  Other
/// members contribute only their invariant checkers, which cost a function each and nothing else.  Generic
/// instances are not read, since the generic's own body names their callees and rooting every instance would keep
/// code the program never reaches (#8429).  `visited` carries the bodies already read between calls; the caller
/// walks the returned ids and calls again until none are added.
func tirCalleeRoots(
  monoInputs: in Map[String, List[LlvmTir.TirUnitInput]],
  reachable: in Map[String, Bool],
  fullPkgs: in Map[String, Bool],
  visited: in Map[Int, Bool],
): List[String] {
  val roots: List[String] = newList()
  var instancesRead = false
  for pkg in mapKeys(monoInputs) {
    match mapGet(monoInputs, pkg) {
      case Some(inputs) -> {
        for f in inputs[0].pkg.funcs {
          addTirCallees(f, inputs[0].names, inputs, reachable, fullPkgs, visited, roots)
        }
        if inputs.count > 1 and not instancesRead {
          instancesRead = true
          val inst = inputs[1]
          for fs in [inst.pkg.funcs, inst.sharedFuncs] {
            for f in fs {
              val isRenderer = match mapGet(inst.names, f.sym.id) {
                case Some(k) -> Str.contains(k, "::__lyric_str_")
                case None -> false
              }
              if isRenderer {
                addTirCallees(f, inst.names, inputs, reachable, fullPkgs, visited, roots)
              }
            }
          }
        }
      }
      case None -> ()
    }
  }
  roots
}

/// One function's part of `tirCalleeRoots`: `names` keys `f`'s own symbol and `inputs` names its callees.
func addTirCallees(
  f: in Tir.TFnDecl,
  names: in Map[Int, String],
  inputs: in List[LlvmTir.TirUnitInput],
  reachable: in Map[String, Bool],
  fullPkgs: in Map[String, Bool],
  visited: in Map[Int, Bool],
  roots: in List[String],
): Unit {
  if visited.containsKey(f.sym.id) {
    return
  }
  val key = match mapGet(names, f.sym.id) { case Some(k) -> k; case None -> return }
  val isRenderer = Str.contains(key, "::__lyric_str_")
  var onlyCheckers = false
  match LlvmTir.tirTopLevelFn(key) {
    case Some(n) -> if not isRenderer and not reachable.containsKey(n.pkg + "." + n.name + "/" + n.arity.toString()) {
      return
    }
    case None -> match LlvmTir.tirImplMember(key) {
      case Some(m) -> if not fullPkgs.containsKey(m.pkg) and not reachable.containsKey(implMarker(m.pkg, m.owner)) {
        return
      }
      case None -> {
        onlyCheckers = true
      }
    }
  }
  val body = match f.body { case Some(b) -> b; case None -> return }
  if not onlyCheckers {
    visited.add(f.sym.id, true)
  }
  val calleeNames = if inputs.count > 1 { inputs[1].names } else { names }
  for cid in LlvmTir.tirDirectCalleeIds(body) {
    val calleeKey = match mapGet(names, cid) { case Some(k) -> Some(value = k); case None -> mapGet(calleeNames, cid) }
    match calleeKey {
      case Some(k) -> match LlvmTir.tirTopLevelFn(k) {
        case Some(n) -> {
          val id = n.pkg + "." + n.name + "/" + n.arity.toString()
          val wanted = if onlyCheckers {
            Str.startsWith(n.name, "__lyric_checked_")
          } else {
            not isRenderer or Str.startsWith(n.pkg, "Std.")
          }
          if wanted and not reachable.containsKey(id) {
            reachable.add(id, true)
            roots.add(id)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
}

/// The TIR of a bundle monomorphised (docs/70 section 7.2, D500) as the code generator receives it,
/// keyed by package: each package's own TIR, then the instances package every unit shares (`tir[1]`).
/// `checkedArith` is the user packages' overflow policy by package name.
func monoTirInputs(
  interner: in DefPathInterner,
  builds: in List[TirBuild.PackageBuild],
  checkedArith: in Map[String, Bool],
  rangeSubjects: in Map[String, Map[String, String]],
  ownContracts: in Bool,
  releaseElided: in Map[String, Bool],
  monoDiagsOut: in List[Diagnostic] = newList(),
  carried: in Option[(SymbolId, String) -> Option[TirBuild.CarriedBody]] = None,
  // The DefPath keys a body carried from a prebuilt interface may name that no package's table holds: its library's
  // private functions and externs, and the collection externs code generation replaces by name.
  externKeys: in List[String] = newList(),
  // The interfaces of the compiled libraries of the build, for the caller-side checks (docs/70 §10.2).
  dep: in TirBuild.DepDefaults = TirBuild.newDepDefaults(),
): Map[String, List[LlvmTir.TirUnitInput]] {
  // The passes in the order docs/70 section 7.2 gives them: `?` is lowered into matches, contract clauses
  // into asserts (the bundled standard library's always run, the own packages' follow the manifest), then
  // the generics are monomorphised, so an instance carries both.
  val shown = pipeShowHelpersTir(interner, builds)
  val ownNames: Map[String, Bool] = newMap()
  for name in mapKeys(checkedArith) {
    ownNames.add(name, true)
  }
  val prop = pipePropagateTir(interner, pipeCallsiteTir(interner, shown.builds, ownNames, dep))
  val unsignedDone = pipeUnsignedTir(prop.pkgs)
  val loopsDone = pipeLoopsTir(unsignedDone)
  val ownPkgs: List[TirBuild.PackageBuild] = newList()
  val stdPkgs: List[TirBuild.PackageBuild] = newList()
  // `checkedArith` has an entry for exactly the own packages (the bundled standard library's have none).
  for pb in loopsDone {
    if checkedArith.containsKey(pb.pkg.name) {
      ownPkgs.add(pb)
    } else {
      stdPkgs.add(pb)
    }
  }
  val ownDone = pipeContractsTir(interner, ownPkgs, ownContracts, stdPkgs, releaseElided)
  val stdDone = pipeContractsTir(interner, stdPkgs, true, ownPkgs)
  if ownDone.count != ownPkgs.count or stdDone.count != stdPkgs.count {
    panic("Lyric.LlvmBridge: the contract pass changed the number of packages of the bundle")
  }
  val elaborated: List[TirBuild.PackageBuild] = newList()
  var oi = 0
  var si = 0
  for pb in loopsDone {
    if checkedArith.containsKey(pb.pkg.name) {
      elaborated.add(ownDone[oi])
      oi = oi + 1
    } else {
      elaborated.add(stdDone[si])
      si = si + 1
    }
  }
  // A prebuilt library's generics are specialised from the bodies its interface carries (docs/76 N-P1).
  val r = match carried {
    case Some(provider) -> pipeMonoTirCarried(interner, elaborated, shown.fns, provider)
    case None -> pipeMonoTirShown(interner, elaborated, shown.fns)
  }
  val byPkg: Map[String, List[LlvmTir.TirUnitInput]] = newMap()
  for d in pipeMonoDiagnostics(r) {
    monoDiagsOut.add(d)
  }
  if r.pkgs.count == 0 or monoDiagsOut.count > 0 {
    return byPkg
  }
  val last = r.pkgs[r.pkgs.count - 1]
  // The names of every package, so a type that only an instance's arguments mention (`IOError` in
  // `Result[Unit, IOError]`) is found by its DefPath key.
  val allNames: Map[Int, String] = newMap()
  for pb in r.pkgs {
    for id in mapKeys(pb.names) {
      match mapGet(pb.names, id) {
        case Some(k) -> if not allNames.containsKey(id) { allNames.add(id, k) }
        case None -> ()
      }
    }
  }
  // What a body carried from a prebuilt library's interface names (a private function of that library) has no
  // entry in any package's name table: the interner that decoded it holds its key.
  for en in last.pkg.symbols {
    if not allNames.containsKey(en.sym.id) {
      match defPathKeyOf(interner, en.sym) {
        case Some(k) -> allNames.add(en.sym.id, k)
        case None -> ()
      }
    }
  }
  for key in externKeys {
    val sym = internDefPathKey(interner, key)
    if not allNames.containsKey(sym.id) {
      allNames.add(sym.id, key)
    }
  }
  val shared: List[Tir.TFnDecl] = newList()
  for pb in r.pkgs {
    for f in pb.pkg.funcs {
      if f.typeParams.count == 0 and not f.isAsync and not f.isGenerator and isSomeBody(f.body) {
        shared.add(f)
      }
    }
  }
  val sharedVals: List[Tir.TModuleVal] = newList()
  for pb in r.pkgs {
    for mv in pb.pkg.vals {
      sharedVals.add(mv)
    }
  }
  val instIn = LlvmTir.TirUnitInput(
    pkg = last.pkg,
    names = allNames,
    census = LlvmTir.newTirCensus(),
    instances = r.instances,
    instCases = last.cases,
    implMethodInsts = r.implMethodInsts,
    sharedFuncs = shared,
    sharedVals = sharedVals
  )
  var i = 0
  while i < r.pkgs.count - 1 {
    val pb = r.pkgs[i]
    val l: List[LlvmTir.TirUnitInput] = newList()
    l.add(
      LlvmTir.TirUnitInput(
        pkg = pb.pkg,
        names = pb.names,
        census = LlvmTir.newTirCensus(),
        contractsElaborated = true,
        checkedArith = match mapGet(checkedArith, pb.pkg.name) { case Some(b) -> b; case None -> false },
        rangeSubjects = match mapGet(rangeSubjects, pb.pkg.name) { case Some(m) -> m; case None -> newMap() }
      )
    )
    l.add(instIn)
    byPkg.add(pb.pkg.name, l)
    i = i + 1
  }
  byPkg
}

func isSomeBody(b: in Option[Tir.TExpr]): Bool {
  match b {
    case Some(_) -> true
    case None -> false
  }
}

/// Each bundled/own file's OWN direct import package names, keyed by its
/// declaring package (#6625): the per-package adjacency `bareTrailing`
/// narrowing walks to approximate "could this call site's package
/// actually reach that candidate's declaring package via imports."
///
/// A package can span multiple files (`docs/19-multi-file-packages.md`),
/// each declaring its own import list, so this MERGES into whatever list
/// already sits under `pkg` rather than skipping once one file has been
/// seen — a first-file-wins skip silently dropped every later file's
/// imports for the same package, which could wrongly narrow `bareTrailing`
/// away from a genuinely-correct candidate (#6952).
pub func addPkgImports(pkgImports: in Map[String, List[String]], f: in SourceFile): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  val imps: List[String] = match mapGet(pkgImports, pkg) {
    case Some(existing) -> existing
    case None -> {
      val fresh: List[String] = newList()
      pkgImports.add(pkg, fresh)
      fresh
    }
  }
  var i = 0
  while i < f.imports.count {
    imps.add(dottedPath(f.imports[i].path))
    i = i + 1
  }
}

/// Record the packages `f` re-exports whole under its package in `reexports`
/// (`PruneIndex.reexports`).
func addPkgReexports(reexports: in Map[String, List[String]], f: in SourceFile): Unit {
  val names = collectReexportNames(f.imports)
  if names.count == 0 {
    return
  }
  val pkg = dottedPath(f.packageDecl.path)
  val have: List[String] = match mapGet(reexports, pkg) {
    case Some(existing) -> existing
    case None -> {
      val fresh: List[String] = newList()
      reexports.add(pkg, fresh)
      fresh
    }
  }
  for n in names {
    if not have.contains(n) {
      have.add(n)
    }
  }
}

/// The function a package-qualified call key names through a facade: `raw`
/// is `<facade>.<name>/<arity>` and a package the facade re-exports (through
/// any chain of `pub use`) declares `<name>/<arity>`.  "" when `raw` names no
/// such function.
func reexportedTarget(
  raw: in String, canonical: in Map[String, String], reexports: in Map[String, List[String]]
): String {
  if reexports.count == 0 {
    return ""
  }
  val slash = Str.lastIndexOfRaw(raw, "/")
  val nameEnd = if slash > 0 { slash } else { raw.length }
  var cut = Str.lastIndexOfRaw(Str.substring(raw, 0, nameEnd), ".")
  while cut > 0 {
    val facade = Str.substring(raw, 0, cut)
    if reexports.containsKey(facade) {
      val rest = Str.substring(raw, cut, raw.length - cut)
      for target in reexportClosureOf(reexports, facade) {
        match mapGet(canonical, target + rest) {
          case Some(t) -> return t
          case None -> ()
        }
      }
    }
    cut = Str.lastIndexOfRaw(Str.substring(raw, 0, cut), ".")
  }
  ""
}

/// BFS transitive closure of packages reachable from `root` via imports
/// (`root` itself included). Used to narrow `bareTrailing` candidates to
/// ones the calling package could plausibly have resolved unambiguously
/// itself — the type checker requires a cross-package callee's package be
/// imported (directly or transitively) for the ORIGINAL unambiguous call
/// to have type-checked at all, so the genuinely-correct candidate is
/// always inside this closure; this can only narrow away UNRELATED
/// same-named/arity candidates, never the real target (#6625).
pub func pkgTransitiveClosure(pkgImports: in Map[String, List[String]], root: in String): Map[String, Bool] {
  val seen: Map[String, Bool] = newMap()
  val worklist: List[String] = newList()
  seen.add(root, true)
  worklist.add(root)
  var wi = 0
  while wi < worklist.count {
    val p = worklist[wi]
    wi = wi + 1
    match mapGet(pkgImports, p) {
      case Some(imps) -> {
        var i = 0
        while i < imps.count {
          val q = imps[i]
          i = i + 1
          if not seen.containsKey(q) {
            seen.add(q, true)
            worklist.add(q)
          }
        }
      }
      case None -> {
      }
    }
  }
  seen
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.4. Function-granularity reachability walk, shared by the single-source
// and multi-package native entry points (#6809): chases every call-key a
// worklist function's body names, resolving through `canonical` (exact
// package-qualified id) and `bareTrailing` (multi-valued UFCS fallback),
// mutating `reachable` and appending newly-discovered ids to `fnWorklist` in
// place — verbatim extraction of `compileToNativeWithFlags`'s original inline
// loop, no behavior change.
//
// `pkgImports` (#6625) narrows `bareTrailing`'s otherwise-bundle-wide
// candidate set per call site to the calling package's own transitive
// import closure — over-inclusive across two co-imported (but otherwise
// unrelated) packages that both happen to declare the same trailing
// name/arity, but no longer sweeps in a same-named candidate from a
// package the caller's own package can't even reach. A full precise fix
// needs receiver-type inference threaded into this syntax-only walk (see
// #6625) — this is a real, sound narrowing in the meantime, not a
// complete one.
// ─────────────────────────────────────────────────────────────────────────────
func reachKey(
  rawTagged: in String,
  curPkg: in String,
  fnWorklist: in List[String],
  canonical: in Map[String, String],
  bareTrailing: in Map[String, List[String]],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  pkgImports: in Map[String, List[String]],
  implTypes: in Map[String, BundledImpl],
  prune: in PruneIndex,
  pkgClosureMemo: in Map[String, Map[String, Bool]],
): Unit {
  // A call key carries the checker's class of its receiver after `@` (#8413):
  // only candidates that class can reach are marked.
  val atIdx = Str.indexOfRaw(rawTagged, "@")
  val raw = if atIdx >= 0 { Str.substring(rawTagged, 0, atIdx) } else { rawTagged }
  val recvCls = if atIdx >= 0 { Str.substring(rawTagged, atIdx + 1, rawTagged.length - atIdx - 1) } else { "" }
  val closure: Map[String, Bool] = if curPkg.length == 0 {
    val none: Map[String, Bool] = newMap()
    none
  } else {
    match mapGet(pkgClosureMemo, curPkg) {
      case Some(c) -> c
      case None -> {
        val c = pkgTransitiveClosure(pkgImports, curPkg)
        pkgClosureMemo.add(curPkg, c)
        c
      }
    }
  }
  if Str.startsWith(raw, "v:") {
    touchPrunedVal(raw, prune, reachable, fnWorklist, pkgOfId, curPkg, closure)
    return
  }
  var target = ""
  if curPkg.length > 0 {
    match mapGet(canonical, curPkg + "." + raw) {
      case Some(t) -> {
        target = t
      }
      case None -> {
      }
    }
  }
  if target.length == 0 {
    match mapGet(canonical, raw) {
      case Some(t) -> {
        target = t
      }
      case None -> {
      }
    }
    // The bare `name/arity` key is the first declaration of that name in any
    // package; a dependency's declaration the caller cannot import is not
    // what the call names.
    if target.length > 0 {
      val tPkg = match mapGet(pkgOfId, target) { case Some(p) -> p; case None -> "" }
      if prune.depPkgs.containsKey(tPkg) and not inCallerScope(tPkg, curPkg, closure) {
        target = ""
      }
    }
  }
  if target.length == 0 {
    target = reexportedTarget(raw, canonical, prune.reexports)
  }
  if target.length > 0 and recvCls.length > 0 and not candidateAcceptsClass(target, recvCls, bodyIndex, prune.nominal) {
    target = ""
  }
  if target.length > 0 and not reachable.containsKey(target) {
    reachable.add(target, true)
    fnWorklist.add(target)
  }
  noteConstructedImplType(raw, curPkg, implTypes, bodyIndex, pkgOfId, reachable, fnWorklist, pkgImports)
  touchPrunedTypeGroups(raw, recvCls, prune, reachable, fnWorklist, curPkg, closure)
  // `raw` may ALSO be a bare UFCS trailing-segment key
  // (`collectCallKeys`'s "cfg.identity.rawHandle()" fallback):
  // resolve it through the multi-valued `bareTrailing` map
  // regardless of whether the ordinary single-valued `canonical`
  // lookup above already matched something (a different type's
  // same-named/arity method, per `registerBareTrailingSegment`'s
  // header) — mark reachable every candidate whose OWN declaring
  // package is within `curPkg`'s transitive import closure
  // (#6625); an empty `curPkg` (should not occur in practice —
  // every id in `pkgOfId` is registered with a real package name)
  // falls back to the old bundle-wide behavior rather than risk
  // silently under-including a genuine callee.
  // The same plain name in several packages: codegen resolves it
  // against the caller's DIRECT imports, so mark exactly those
  // candidates (not the whole transitive closure, which would pull
  // in unrelated packages' host seams).
  match mapGet(bareTrailing, "=" + raw) {
    case Some(sameName) -> {
      val direct: List[String] = match mapGet(pkgImports, curPkg) { case Some(d) -> d; case None -> newList() }
      for cand in sameName {
        val candPkg = match mapGet(pkgOfId, cand) { case Some(p) -> p; case None -> "" }
        var allowed = candPkg == curPkg
        for dp in direct {
          if dp == candPkg {
            allowed = true
          }
        }
        if allowed and recvCls.length > 0 and not candidateAcceptsClass(cand, recvCls, bodyIndex, prune.nominal) {
          allowed = false
        }
        if allowed and not reachable.containsKey(cand) {
          reachable.add(cand, true)
          fnWorklist.add(cand)
        }
      }
    }
    case None -> {
    }
  }
  match mapGet(bareTrailing, raw) {
    case Some(targets) -> {
      var ti = 0
      while ti < targets.count {
        val bt = targets[ti]
        ti = ti + 1
        val btPkg = match mapGet(pkgOfId, bt) { case Some(p) -> p; case None -> "" }
        val inClosure = curPkg.length == 0 or btPkg == curPkg or closure.containsKey(btPkg)
        val classOk = recvCls.length == 0 or candidateAcceptsClass(bt, recvCls, bodyIndex, prune.nominal)
        if inClosure and classOk and not reachable.containsKey(bt) {
          reachable.add(bt, true)
          fnWorklist.add(bt)
        }
      }
    }
    case None -> {
    }
  }
  // The async process leaf (D-N-023): the codegen intercept
  // redirects in-coroutine `Std.Process.runCapture` /
  // `runCaptureWithInput` calls to the kernel's async seam, a
  // target no Lyric source names — keep the seam (and everything
  // its body pulls in) reachable whenever either is.
  // Arity-coupled to the intercept in llvm_codegen.l — change
  // both together (#5108).
  // The socket twins of the async I/O reactor (#8494), the same way.
  val twinKey = nativeAsyncTwinKey(target)
  if twinKey != "" {
    match mapGet(canonical, twinKey) {
      case Some(seam) -> {
        if not reachable.containsKey(seam) {
          reachable.add(seam, true)
          fnWorklist.add(seam)
        }
      }
      case None -> {
      }
    }
  }
  if target == "Std.Process.runCapture/3" or target == "Std.Process.runCaptureWithInput/4" {
    match mapGet(canonical, "Std.ProcessCaptureHost.hostRunCaptureListAsync/4") {
      case Some(seam) -> {
        if not reachable.containsKey(seam) {
          reachable.add(seam, true)
          fnWorklist.add(seam)
        }
      }
      case None -> {
      }
    }
  }
}

// The reachability ids of the entry points `Lyric.CallsiteExpand` appends beside `decl`.
func entryPointIds(pkg: in String, decl: in FunctionDecl): List[String] {
  val res: List[String] = newList()
  res.add(pkg + "." + preName(decl.name) + "/" + toString(decl.params.count + 1))
  res.add(pkg + "." + bodyName(decl.name) + "/" + toString(decl.params.count))
  res
}

func walkReachableFns(
  fnWorklist: in List[String],
  canonical: in Map[String, String],
  bareTrailing: in Map[String, List[String]],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  pkgImports: in Map[String, List[String]],
  implTypes: in Map[String, BundledImpl],
  prune: in PruneIndex,
): Unit {
  val pkgClosureMemo: Map[String, Map[String, Bool]] = newMap()
  var pri = 0
  var wfi = 0
  while wfi < fnWorklist.count or pri < prune.pending.count {
    while pri < prune.pending.count {
      val rk = prune.pending[pri]
      pri = pri + 1
      reachKey(
        rk.key,
        rk.pkg,
        fnWorklist,
        canonical,
        bareTrailing,
        bodyIndex,
        pkgOfId,
        reachable,
        pkgImports,
        implTypes,
        prune,
        pkgClosureMemo
      )
    }
    if wfi >= fnWorklist.count {
      continue
    }
    val cur = fnWorklist[wfi]
    wfi = wfi + 1
    val curPkg = match mapGet(pkgOfId, cur) { case Some(p) -> p; case None -> "" }
    match mapGet(bodyIndex, cur) {
      case Some(decl) -> {
        // The caller-side entry points of a reachable function (docs/70 §10.2): only the typed-IR rewrite names them.
        for id in entryPointIds(curPkg, decl) {
          if bodyIndex.containsKey(id) and not reachable.containsKey(id) {
            reachable.add(id, true)
            fnWorklist.add(id)
          }
        }
        val keys: List[String] = newList()
        val fnRecv = match mapGet(prune.recvOfId, cur) { case Some(m) -> m; case None -> noRecvClasses() }
        collectFnBodyKeys(decl, keys, fnRecv)
        var ki = 0
        while ki < keys.count {
          val raw = keys[ki]
          ki = ki + 1
          reachKey(
            raw,
            curPkg,
            fnWorklist,
            canonical,
            bareTrailing,
            bodyIndex,
            pkgOfId,
            reachable,
            pkgImports,
            implTypes,
            prune,
            pkgClosureMemo
          )
        }
      }
      case None -> {
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.5. Codegen -> IR -> clang link, shared by the single-source
// (`compileToNativeWithFlags`) and multi-package (`compileProjectToNativeWithFlags`)
// entry points (#6809): everything downstream of "here are the codegen units"
// is target-triple/clang-invocation plumbing that neither cares how many
// source packages contributed the units.
// ─────────────────────────────────────────────────────────────────────────────
// Whether the code generator emitted the C entry point, which it does for the entry package's `func main()`.
func hasEntryPoint(npkg: in NPackage, triple: in String): Bool {
  val entry = entryNameForTriple(triple)
  for f in npkg.functions {
    if f.name == entry {
      return true
    }
  }
  false
}

func linkAndEmitNative(
  units: in List[CodegenUnit],
  ownUnits: in Int,
  outputPath: in String,
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  shape: in String,
  componentPkgs: in List[ComponentPkg],
  pluginAbi: in String,
  link: in Option[PrebuiltLink],
  initOrder: in List[String],
): Bool {
  // Resolve the target triple before codegen (the datalayout depends
  // on it, as does how a by-value record crosses the C boundary).
  var effTriple = normalizeNativeTriple(triple)
  if effTriple.length == 0 {
    effTriple = normalizeNativeTriple(detectHostTriple())
  }
  // docs/67 §4.2: a by-value aggregate the target's C ABI lowering does not
  // cover (#8009).
  if DiagUtil.diagReportAndAbort(nativeByValueExternDiagnostics(units, effTriple)) {
    return false
  }
  val isWasm = isWasmTriple(effTriple)
  val isWindows = isWindowsTriple(effTriple)
  // docs/67 G9: one Windows target, with the MSVC C runtime and ABI.
  if isWindows and effTriple != windowsTriple {
    Console.error(
      "error[N0025]: unsupported Windows target '" + effTriple + "'; the native backend targets " + windowsTriple +
        " (pass --triple " +
        windowsTriple +
        ")"
    )
    return false
  }
  val spec = parseShapeSpec(shape)
  val isComponent = spec.base == "component"
  val isModule = spec.base == "module"
  val isPlugin = spec.base == "plugin"
  val witVersion = if spec.version.length > 0 { spec.version } else { componentVersion() }
  if spec.base.length > 0 and not isModule and not isComponent and not isPlugin {
    Console.error(
      "error[N0012]: unknown native output shape '" + spec.base +
        "'; the native shapes are 'plugin' (a trusted plugin library) and the wasm32 shapes 'module' and 'component'"
    )
    return false
  }
  val targetOs = nativeTargetOs(effTriple)
  if isPlugin and not (targetOs == "linux" or targetOs == "macos") {
    Console.error(
      "error[N0027]: --shape plugin builds a trusted plugin library for a Linux or macOS host; " +
        (
          if isWasm {
            "wasm32 has no dynamic loading"
          } else {
            "a " + effTriple + " library cannot import the runtime from the host that loads it"
          }
        ) +
        " (docs/69 §10); build a process or wasm payload instead"
    )
    return false
  }
  if (isModule or isComponent) and not isWasm {
    Console.error("error[N0011]: --shape " + spec.base + " needs a wasm32 triple (pass --triple wasm32-wasi)")
    return false
  }
  // The host imports of the prebuilt libraries linked in, each with its library: a `--shape module` build's glue
  // serves them and a component lowers them, and an executable refuses the ones its linked module still imports.
  val libraryImports = match link {
    case Some(l) -> if l.library.length == 0 and l.stdlibDir.length == 0 {
      libraryWasmImports(l.loaded)
    } else {
      newList()
    }
    case None -> newList()
  }
  // A component also declares the host imports of the prebuilt libraries linked in, each lowered by a C wrapper that
  // defines the symbol the library's archive calls.
  var allComponentPkgs = componentPkgs
  if isComponent and libraryImports.count > 0 {
    allComponentPkgs = match withLibraryImportPkgs(componentPkgs, libraryImports) {
      case Ok(p) -> p
      case Err(why) -> {
        Console.error("error[N0018]: " + why)
        return false
      }
    }
  }
  if isComponent {
    val clash = importConflict(allComponentPkgs)
    if clash.length > 0 {
      Console.error("error[N0019]: " + clash)
      return false
    }
  }
  val allExports = collectWasmExportsOfShaped(units, if isModule or isComponent { ownUnits } else { 0 }, isComponent)
  var wasmExports = if isModule { withoutReservedJsNames(allExports) } else { allExports }
  if isModule and libraryImports.count > 0 {
    wasmExports = wasmExports.copy(imports = withLibraryImports(wasmExports.imports, libraryImports))
  }
  // A wasm32 library declares imports its consumer satisfies; its record lists them.
  val buildsArchive = match link { case Some(l) -> isWasm and l.library.length > 0; case None -> false }
  var ui = 0
  while ui < units.count {
    if units[ui].wasmImports.count > 0 and not isModule and not units[ui].prebuilt and not buildsArchive {
      Console.error(
        "error[N0015]: package " + units[ui].pkgName +
          " declares a @wasmImport extern func, which only a --shape module build can satisfy (build with --triple wasm32-wasi --shape module)"
      )
      return false
    }
    ui = ui + 1
  }
  if isComponent {
    markComponentHostTaskExterns(units, allComponentPkgs)
  }
  if wasmExports.importErrors.count > 0 {
    var ii = 0
    while ii < wasmExports.importErrors.count {
      Console.error(wasmExports.importErrors[ii])
      ii = ii + 1
    }
    return false
  }

  // The standard library built to archives: what cannot be lowered is a stub, recorded in its build records.
  val unlowerable: Map[String, String] = newMap()
  val separate = match link {
    case Some(l) -> {
      val prebuiltInits: Map[String, Bool] = newMap()
      for p in l.loaded {
        prebuiltInits[p.name] = linkedSymbols(p).containsKey(p.name + ".__lyric_init")
      }
      Some(
        value = NativeSeparate(
          prebuiltInits = prebuiltInits,
          tolerateUnlowerable = l.stdlibDir.length > 0,
          unlowerable = unlowerable
        )
      )
    }
    case None -> None
  }
  var npkg = codegenNativeBundle(units, effTriple, separate, initOrder)
  // Without `--shape` and outside a library build the result is an executable, which needs an entry point.
  val buildsLibrary = match link { case Some(l) -> l.library.length > 0 or l.stdlibDir.length > 0; case None -> false }
  if spec.base.length == 0 and not buildsLibrary and not hasEntryPoint(npkg, effTriple) {
    Console.error(
      "error[N0038]: an executable needs a `func main()` with no parameters, and package " + units[0].pkgName +
        " declares none; a library has no executable to link: publish it with `lyric publish` (docs/76), or build a " +
        "`--shape` output a host loads"
    )
    return false
  }
  if isModule and isSome(separate) {
    wasmExports = withSymbolNames(wasmExports, npkg)
  }
  if isComponent and isSome(separate) {
    allComponentPkgs = withShimSymbols(allComponentPkgs, npkg)
  }
  // The census of the packages being built, then the standard library's bundled slice.
  val tirTotal = LlvmTir.newTirCensus()
  val tirBundled = LlvmTir.newTirCensus()
  var anyTir = false
  var anyBundledTir = false
  var tui = 0
  while tui < units.count {
    for ti in units[tui].tir {
      val into = if tui < ownUnits { tirTotal } else { tirBundled }
      if tui < ownUnits {
        anyTir = true
      } else {
        anyBundledTir = true
      }
      for l in ti.census.lowered {
        into.lowered.add(l)
      }
      for f in ti.census.fallbacks {
        into.fallbacks.add(f)
      }
    }
    tui = tui + 1
  }
  if anyTir and LlvmTir.tirCensusRequested() {
    for line in LlvmTir.tirCensusLines(tirTotal) {
      Console.error(line)
    }
  }
  if anyBundledTir and LlvmTir.tirCensusRequested() {
    for line in LlvmTir.tirCensusLines(tirBundled, " (bundled stdlib)") {
      Console.error(line)
    }
  }
  if LlvmTir.tirTraceRequested() {
    for l in tirTotal.lowered {
      Console.error("  lowered: " + l)
    }
    for l in tirBundled.lowered {
      Console.error("  lowered (bundled): " + l)
    }
  }
  if isPlugin and not addPluginEntryPoint(npkg, units[0].pkgName) {
    Console.error(
      "error[N0028]: --shape plugin builds a trusted plugin library from a package with a @plugin record, and package " +
        units[0].pkgName +
        " declares none (docs/69 §10)"
    )
    return false
  }
  // A program that can load trusted plugins exports its whole runtime, so a
  // plugin library (which carries no runtime of its own) binds to it.
  val loadsPlugins = reachesTrustedPluginLoader(npkg)
  match link {
    case Some(l) -> {
      if l.stdlibDir.length > 0 {
        return emitStdlibArchives(npkg, units, l, effTriple, optLevel, extraClangFlags, unlowerable)
      }
      if l.library.length > 0 {
        return emitNativeArchive(npkg, units, l, outputPath, effTriple, optLevel, extraClangFlags)
      }
      val prebuilt: Map[String, Bool] = newMap()
      for n in l.elsewhere {
        prebuilt[n] = true
      }
      val noneOwn: Map[String, Bool] = newMap()
      npkg = partitionNativePackage(npkg, noneOwn, prebuilt, true)
      val unlinked = unlinkedSymbolErrors(npkg, l.loaded)
      if unlinked.count > 0 {
        for e in unlinked {
          Console.error(e)
        }
        return false
      }
      if wantsAsan(extraClangFlags) {
        npkg = withAddressSanitizer(npkg)
      }
    }
    case None -> ()
  }
  val ll = lowerNativePackage(npkg)

  val llPath = outputPath + ".ll"
  match File.writeText(llPath, ll) {
    case Ok(_) -> {
    }
    case Err(e) -> {
      Console.error("error[N0002]: cannot write LLVM IR to " + llPath + ": " + IOError.message(e))
      return false
    }
  }

  val windowsAsan = isWindows and wantsAsan(extraClangFlags)
  val rtPath = if isWasm {
    findWasmRtArchive()
  } else if isWindows {
    findWindowsRtArchive(windowsAsan)
  } else {
    findLyricRtArchive()
  }
  if rtPath.length == 0 {
    if windowsAsan {
      Console.error(
        "error[N0003]: the Windows lyric_rt_md archive an AddressSanitizer build links was not found (set LYRIC_RT_WINDOWS_MD_PATH, or build it with `make -C lyric-rt windows`)"
      )
    } else if isWindows {
      Console.error(
        "error[N0003]: the Windows lyric_rt archive was not found (set LYRIC_RT_WINDOWS_PATH, or build it with `make -C lyric-rt windows`)"
      )
    } else if isWasm {
      Console.error(
        "error[N0003]: the wasm32 lyric_rt archive was not found (set LYRIC_RT_WASM32_PATH, or build it with `make -C lyric-rt wasm32-wasi WASI_SDK=<wasi-sdk>`)"
      )
    } else {
      Console.error("error[N0003]: lyric_rt.a not found (set LYRIC_RT_PATH, or build it with `make -C lyric-rt`)")
    }
    Console.error("  the LLVM IR was written to " + llPath)
    return false
  }
  val wasiSdk = if isWasm { findWasiSdk() } else { "" }
  if isWasm and wasiSdk.length == 0 {
    Console.error(
      "error[N0009]: a wasm32 build needs a wasi-sdk (set WASI_SDK_PATH to its install directory, e.g. /opt/wasi-sdk; docs/35 section 5.1)"
    )
    Console.error("  the LLVM IR was written to " + llPath)
    return false
  }

  val effOpt = if optLevel.length > 0 { optLevel } else { "2" }
  val clangArgs: List[String] = newList()
  clangArgs.add("-O" + effOpt)
  var xi = 0
  while xi < extraClangFlags.count {
    clangArgs.add(extraClangFlags[xi])
    xi = xi + 1
  }
  if isWasm {
    clangArgs.add("--target=" + effTriple)
    clangArgs.add("--sysroot=" + Path.join(Path.join(wasiSdk, "share"), "wasi-sysroot"))
    // wasm-ld only WARNS when a call's signature differs from the callee's
    // definition and then compiles the call to a trap; make that a link error
    // so an extern declared with the wrong width fails the build.
    clangArgs.add("-Wl,--fatal-warnings")
    if isModule {
      appendWasmModuleLinkArgs(clangArgs, wasmExports, shapeStackSize(spec))
    }
    if isComponent {
      clangArgs.add("-mexec-model=reactor")
      clangArgs.add("-Wl,-z,stack-size=" + shapeStackSize(spec))
    }
  } else if isWindows {
    // lld-link on every host: it is part of every LLVM install, so a Linux
    // host cross-links with the MSVC CRT and Windows SDK named by the
    // INCLUDE/LIB environment variables, and a Windows host needs no
    // Visual Studio link.exe.
    clangArgs.add("--target=" + effTriple)
    clangArgs.add("-fuse-ld=lld")
    if windowsAsan {
      // Windows AddressSanitizer runs only with the DLL C runtime; `-D_DLL`
      // makes the link step pick the matching runtime thunk.
      clangArgs.add("-fms-runtime-lib=dll")
      clangArgs.add("-D_DLL")
    }
  } else if triple.length > 0 {
    clangArgs.add("--target=" + triple)
  }
  // The component shape compiles generated C wrappers (canonical-ABI lift and
  // lower) into the same link, and links to a core module that is componentised
  // afterwards.
  val cabiPath = wasmGlueStem(outputPath) + ".cabi.c"
  val coreOut = if isComponent { wasmGlueStem(outputPath) + ".core.wasm" } else { outputPath }
  // The trusted-plugin ABI fingerprint, as a C function of the plugin library
  // (`lyric_plugin_abi_v1`) or of a host that loads plugins
  // (`lyric_plugin_host_abi_v1`), and the plugin library's export list.
  val pluginStubPath = outputPath + ".plugin.c"
  val pluginMapPath = outputPath + ".plugin.map"
  if isPlugin or loadsPlugins {
    match File.writeText(pluginStubPath, pluginAbiStub(pluginAbi, isPlugin, loadsPlugins)) {
      case Ok(_) -> ()
      case Err(e) -> {
        Console.error("error[N0002]: cannot write " + pluginStubPath + ": " + IOError.message(e))
        return false
      }
    }
    clangArgs.add(pluginStubPath)
  }
  if isPlugin {
    clangArgs.add("-fPIC")
    if targetOs == "macos" {
      clangArgs.add("-dynamiclib")
      clangArgs.add("-Wl,-undefined,dynamic_lookup")
      clangArgs.add("-Wl,-exported_symbol,_lyric_plugin_abi_v1")
      clangArgs.add("-Wl,-exported_symbol,_lyric_plugin_entry_v1")
    } else {
      match File.writeText(pluginMapPath, "{\n  global: lyric_plugin_abi_v1; lyric_plugin_entry_v1;\n  local: *;\n};\n") {
        case Ok(_) -> ()
        case Err(e) -> {
          Console.error("error[N0002]: cannot write " + pluginMapPath + ": " + IOError.message(e))
          return false
        }
      }
      clangArgs.add("-shared")
      clangArgs.add("-Wl,--version-script=" + pluginMapPath)
    }
  }
  if isComponent {
    match File.writeText(cabiPath, renderCabi(allComponentPkgs, witVersion)) {
      case Ok(_) -> ()
      case Err(e) -> {
        Console.error("error[N0013]: cannot write the component wrappers " + cabiPath + ": " + IOError.message(e))
        return false
      }
    }
    clangArgs.add(cabiPath)
  }
  clangArgs.add(llPath)
  match link {
    case Some(l) -> {
      clangArgs.add("-ffunction-sections")
      clangArgs.add("-fdata-sections")
      if targetOs == "linux" {
        clangArgs.add("-Wl,--gc-sections")
      } else if targetOs == "macos" {
        clangArgs.add("-Wl,-dead_strip")
      }
      if l.lto {
        clangArgs.add("-flto=thin")
        // Apple's linker reads the bitcode Apple clang writes (#10340); elsewhere only lld is known to.
        if targetOs != "macos" and not isWasm {
          clangArgs.add("-fuse-ld=lld")
        }
      }
      for a in l.archives {
        clangArgs.add(a)
      }
    }
    case None -> ()
  }
  if isPlugin {
    // No runtime of its own: its lyric_rt references bind to the host's.
    ()
  } else if loadsPlugins and not isWasm and not isWindows {
    if targetOs == "macos" {
      clangArgs.add("-Wl,-force_load," + rtPath)
      clangArgs.add("-Wl,-export_dynamic")
    } else {
      clangArgs.add("-rdynamic")
      clangArgs.add("-Wl,--whole-archive")
      clangArgs.add(rtPath)
      clangArgs.add("-Wl,--no-whole-archive")
    }
  } else {
    clangArgs.add(rtPath)
  }
  if isWindows {
    // The math functions are part of the UCRT, and there is no libpthread or
    // libdl: threads, sockets and TLS use the Win32 API.
    for lib in windowsSystemLibs() {
      clangArgs.add(lib)
    }
  } else {
    clangArgs.add("-lm")
  }
  if not isWasm and not isWindows {
    clangArgs.add("-lpthread")
    // libdl for the lyric_tls.c OpenSSL seam's dlopen/dlsym (a no-op stub on
    // glibc >= 2.34; a real dependency on older glibc / musl). A program that
    // never references the TLS seam does not pull lyric_tls.o from the archive,
    // so this stays inert for non-TLS binaries. docs/61 §7, issue #5890.
    clangArgs.add("-ldl")
  }
  var li = 0
  while li < npkg.nativeLibs.count {
    if not (isWindows and isWindowsCrtLibrary(npkg.nativeLibs[li])) {
      clangArgs.add(nativeLinkArg(npkg.nativeLibs[li], isWindows, nativeTargetOs(effTriple) == "macos"))
    }
    li = li + 1
  }
  clangArgs.add("-o")
  clangArgs.add(if isWindows { nativeExecutablePath(coreOut, effTriple) } else { coreOut })
  val clangExe = if isWasm { Path.join(Path.join(wasiSdk, "bin"), "clang") } else { "clang" }
  match Process.runCapture(clangExe, clangArgs, 300000) {
    case Ok(res) -> {
      if res.exitCode != 0 {
        Console.error("error[N0004]: clang failed while compiling " + llPath + ":")
        Console.error(res.stderr)
        return false
      }
    }
    case Err(e) -> {
      if isWasm {
        Console.error(
          "error[N0001]: the wasi-sdk clang could not be run (" + clangExe +
            "); check that $WASI_SDK_PATH points at an installed wasi-sdk"
        )
        Console.error("  the LLVM IR was written to " + llPath)
      } else {
        Console.error(
          "error[N0001]: clang was not found on PATH (install it via your platform's package manager: `apt install clang`, Xcode CLI tools, ...)"
        )
        Console.error("  the LLVM IR was written to " + llPath + "; compile it manually with:")
        if isWindows {
          Console.error(
            "  clang --target=" + effTriple + " -fuse-ld=lld -O" + effOpt + " " + llPath + " " + rtPath + " " +
              Str.joinList(" ", windowsSystemLibs()) +
              " -o " +
              nativeExecutablePath(outputPath, effTriple)
          )
        } else {
          Console.error("  clang -O" + effOpt + " " + llPath + " " + rtPath + " -lm -lpthread -ldl -o " + outputPath)
        }
      }
      Console.error("  (" + e + ")")
      return false
    }
  }
  if windowsAsan and not bundleWindowsAsanDll(nativeExecutablePath(coreOut, effTriple), effTriple) {
    return false
  }
  // Keep the workspace clean on success; the .ll is a build
  // intermediate (re-emit with a failing clang run or via LYRIC_RT_PATH
  // tricks when debugging).
  var glueExports = wasmExports
  if isWasm and libraryImports.count > 0 {
    val linkedModule = match File.readBytes(coreOut) {
      case Ok(b) -> wasmModuleImports(b)
      case Err(e) -> {
        Console.error("error[N0002]: cannot read " + coreOut + ": " + IOError.message(e))
        return false
      }
    }
    val present = match linkedModule {
      case Some(m) -> m
      case None -> {
        Console.error("error[N0013]: the linked module " + coreOut + " cannot be read as wasm")
        return false
      }
    }
    if isModule {
      glueExports = wasmExports.copy(imports = linkedImportsOnly(wasmExports.imports, libraryImports, present))
    } else {
      var refused = 0
      for li in libraryImports {
        if present.containsKey(importKey(li.call.module, li.call.name)) {
          Console.error(
            "error[N0015]: the prebuilt library '" + li.library + "' imports " + li.call.module + "." + li.call.name +
              " from the host, which only a --shape module build can satisfy (build with --triple wasm32-wasi --shape module)"
          )
          refused = refused + 1
        }
      }
      if refused > 0 {
        return false
      }
    }
  }
  if isModule {
    if not writeWasmGlue(outputPath, glueExports) {
      return false
    }
  }
  if isComponent {
    if not buildComponent(coreOut, outputPath, allComponentPkgs, witVersion, spec.world, spec.witOut, spec.jsBindings) {
      return false
    }
  }
  if Environment.getVarOrDefault("LYRIC_KEEP_LL", "").length == 0 {
    match File.deleteFile(llPath) {
      case Ok(_) -> {
      }
      case Err(_) -> {
      }
    }
    if isPlugin or loadsPlugins {
      val _ = File.deleteFile(pluginStubPath)
      val _ = File.deleteFile(pluginMapPath)
    }
    if isComponent {
      match File.deleteFile(cabiPath) {
        case Ok(_) -> ()
        case Err(_) -> ()
      }
      match File.deleteFile(coreOut) {
        case Ok(_) -> ()
        case Err(_) -> ()
      }
    }
  }
  true
}

// ── Host imports of prebuilt libraries (docs/76 §12 N-P4) ─────────────────────
/// A host import one of the prebuilt libraries declares.
record LibraryImport {
  library: String
  call: WasmImport
}

func libraryWasmImports(loaded: in List[PrebuiltPackage]): List[LibraryImport] {
  val found: List[LibraryImport] = newList()
  for p in loaded {
    for w in p.buildRecord.wasmImports {
      found.add(
        LibraryImport(
          library = p.name,
          call = WasmImport(module = w.module, name = w.name, paramNames = w.paramNames, params = w.params, ret = w.ret)
        )
      )
    }
  }
  found
}

// The name `Lyric.WasmGlue.wasmModuleImports` keys an import by.
func importKey(module: in String, name: in String): String {
  module + "\u{0000}" + name
}

// `own`, then the libraries' imports whose module and name are not already there.
func withLibraryImports(own: in List[WasmImport], libraries: in List[LibraryImport]): List[WasmImport] {
  val all: List[WasmImport] = newList()
  val seen: Map[String, Bool] = newMap()
  for i in own {
    all.add(i)
    seen[importKey(i.module, i.name)] = true
  }
  for li in libraries {
    val key = importKey(li.call.module, li.call.name)
    if not seen.containsKey(key) {
      seen[key] = true
      all.add(li.call)
    }
  }
  all
}

// `pkgs`, then one package per library that imports from the host.
func withLibraryImportPkgs(
  pkgs: in List[ComponentPkg], libraries: in List[LibraryImport]
): Result[List[ComponentPkg], String] {
  val all: List[ComponentPkg] = newList()
  for p in pkgs {
    all.add(p)
  }
  val byLibrary: Map[String, List[WasmImport]] = newMap()
  val order: List[String] = newList()
  for li in libraries {
    match mapGet(byLibrary, li.library) {
      case Some(calls) -> calls.add(li.call)
      case None -> {
        val calls: List[WasmImport] = newList()
        calls.add(li.call)
        byLibrary[li.library] = calls
        order.add(li.library)
      }
    }
  }
  for name in order {
    match mapGet(byLibrary, name) {
      case Some(calls) -> match libraryImportPkg(name, calls) {
        case Ok(p) -> all.add(p)
        case Err(why) -> return Err(error = why)
      }
      case None -> ()
    }
  }
  Ok(value = all)
}

// The export shims of a component in a build that links libraries carry their arity (docs/76 §3): none, or the call
// index an async export takes.
func withShimSymbols(pkgs: in List[ComponentPkg], npkg: in NPackage): List[ComponentPkg] {
  val defined: Map[String, Bool] = newMap()
  for f in npkg.functions {
    defined[f.name] = true
  }
  val renamed: List[ComponentPkg] = newList()
  for p in pkgs {
    val exports: List[CExport] = newList()
    for e in p.exports {
      exports.add(e.copy(wasmName = definedSymbol(e.wasmName, defined), postName = definedSymbol(e.postName, defined)))
    }
    renamed.add(p.copy(exports = exports))
  }
  renamed
}

func definedSymbol(name: in String, defined: in Map[String, Bool]): String {
  if name.length == 0 or defined.containsKey(name) {
    return name
  }
  for suffix in [".0", ".1"] {
    if defined.containsKey(name + suffix) {
      return name + suffix
    }
  }
  name
}

// A build that links libraries names every function with its arity (docs/76 §3), so a module exports, and its glue
// calls, the symbol rather than `<Pkg>.<name>`.  An export is never overloaded, so the arity names one function.
func withSymbolNames(set: in WasmExportSet, npkg: in NPackage): WasmExportSet {
  val defined: Map[String, Bool] = newMap()
  for f in npkg.functions {
    defined[f.name] = true
  }
  val exports: List[WasmExport] = newList()
  for e in set.exports {
    val suffixed = e.wasmName + "." + e.params.count.toString()
    exports.add(
      if not defined.containsKey(e.wasmName) and defined.containsKey(suffixed) { e.copy(wasmName = suffixed) } else { e }
    )
  }
  set.copy(exports = exports)
}

// `imports` without the ones only a library declares that the linked module does not import: the link drops library
// code nothing calls, and the glue must not demand a host function for it.
func linkedImportsOnly(
  imports: in List[WasmImport], libraries: in List[LibraryImport], present: in Map[String, Bool]
): List[WasmImport] {
  val fromLibrary: Map[String, Bool] = newMap()
  for li in libraries {
    fromLibrary[importKey(li.call.module, li.call.name)] = true
  }
  val kept: List[WasmImport] = newList()
  for i in imports {
    val key = importKey(i.module, i.name)
    if present.containsKey(key) or not fromLibrary.containsKey(key) {
      kept.add(i)
    }
  }
  kept
}

// ── Trusted plugins (docs/69 §10, D231) ──────────────────────────────────────
// The C symbols of the in-process plugin ABI, version 1.
val pluginEntrySymbol: String = "lyric_plugin_entry_v1"

val pluginAbiSymbol: String = "lyric_plugin_abi_v1"

val pluginHostAbiSymbol: String = "lyric_plugin_host_abi_v1"

// The runtime symbol only the trusted-plugin kernel calls.
val pluginOpenSymbol: String = "lyric_plugin_dl_open"

/// The fingerprint a trusted native plugin and the host that loads it must
/// share: objects cross between their code with no copying, so both must
/// come from the same compiler release and the same declarations of the
/// boundary packages (`Std.Core`, `Std.JsonValue`, `Std.JsonRpc`,
/// `Std.Plugin`).  A SHA-256 over the release version and those packages'
/// sources, as hex.
pub func pluginAbiFingerprint(stdlibFiles: in List[NativeStdlibFile]): String {
  var text = "lyric-plugin-abi-1\n" + Ver.VERSION() + "\n"
  for name in ["core.l", "json_value.l", "json_rpc.l", "plugin.l"] {
    for f in stdlibFiles {
      val norm = Str.replace(f.path, "\\", "/")
      if Str.endsWith(norm, "/std/" + name) {
        text = text + name + "\n" + f.source + "\n"
      }
    }
  }
  Hash.sha256OfBytes(Enc.encodeUtf8(text))
}

/// The C file that gives a plugin library (`isPlugin`) or a host that loads
/// plugins (`isHost`) its ABI fingerprint function.
func pluginAbiStub(abi: in String, isPlugin: in Bool, isHost: in Bool): String {
  var c = "/* Generated by lyric build: the trusted-plugin ABI fingerprint (docs/69 section 10). */\n"
  if isPlugin {
    c = c + "const char* " + pluginAbiSymbol + "(void) { return \"" + abi + "\"; }\n"
  }
  if isHost {
    c = c + "const char* " + pluginHostAbiSymbol + "(void) { return \"" + abi + "\"; }\n"
  }
  c
}

/// Whether the program reaches the trusted-plugin loader (it calls
/// `lyric_plugin_dl_open`), and so must export its runtime.
func reachesTrustedPluginLoader(npkg: in NPackage): Bool {
  for d in npkg.externDecls {
    if d.name == pluginOpenSymbol {
      return true
    }
  }
  false
}

/// Append `lyric_plugin_entry_v1` to a `--shape plugin` build: a C function
/// returning a fresh server from the generated `lyricPluginServerV1`.  False
/// when the package has no such function (it declares no `@plugin` record).
func addPluginEntryPoint(npkg: in NPackage, pkgName: in String): Bool {
  val serverFn = pkgName + "." + PluginExpand.trustedServerEntryName()
  for f in npkg.functions {
    if f.name == serverFn and f.params.count == 0 and not f.isExtern {
      val body: List[NInsn] = newList()
      body.add(NLabel(name = "entry"))
      val noArgs: List[NArg] = newList()
      body.add(NCall(dest = "server", retTy = f.retTy, fn = NGlobal(name = f.name), args = noArgs))
      body.add(NRet(ty = f.retTy, value = NLocal(name = "server")))
      val noParams: List[NParam] = newList()
      val noAttrs: List[String] = newList()
      npkg.functions.add(
        NFunc(
          name = pluginEntrySymbol,
          params = noParams,
          retTy = f.retTy,
          isPublic = true,
          isExtern = false,
          body = body,
          attributes = noAttrs
        )
      )
      return true
    }
  }
  false
}

/// The WIT package version of a component whose build was given no version (no
/// `[wasm] version` and no project version).
func componentVersion(): String {
  "0.1.0"
}

/// A component's promise host import is reached through a generated C function
/// that returns the pending host task (D184 item 5).  Record each one as a
/// module-less promise import so codegen declares it returning the task and
/// awaits every call, as it does a `--shape module` promise import.
func markComponentHostTaskExterns(units: in List[CodegenUnit], pkgs: in List[ComponentPkg]): Unit {
  for p in pkgs {
    for h in p.imports {
      if h.isPromise {
        for u in units {
          for ef in u.externs {
            if ef.symbol == h.cSym and not wasmImportIsPromise(u.wasmImports, ef.symbol) {
              u.wasmImports.add(WasmImportDecl(symbol = ef.symbol, module = "", problem = "", isPromise = true))
            }
          }
        }
      }
    }
  }
}

/// Locate `wasm-tools`: `$WASM_TOOLS`, else `wasm-tools` on PATH.
func findWasmTools(): String {
  val env = Environment.getVarOrDefault("WASM_TOOLS", "")
  if env.length > 0 {
    return env
  }
  "wasm-tools"
}

/// Run one `wasm-tools` step; false (after printing `N0016`) on failure.
func runWasmTools(args: in List[String], what: in String): Bool {
  match Process.runCapture(findWasmTools(), args, 300000) {
    case Ok(res) -> {
      if res.exitCode != 0 {
        Console.error("error[N0016]: wasm-tools failed while " + what + ":")
        Console.error(res.stderr)
        return false
      }
      true
    }
    case Err(e) -> {
      Console.error(
        "error[N0016]: wasm-tools could not be run (" + findWasmTools() +
          "); install it (docs/35 section 5.1) or point $WASM_TOOLS at the binary (" +
          e +
          ")"
      )
      false
    }
  }
}

/// Wrap the linked core module `corePath` as a WASI component at `outputPath`:
/// write `<stem>.wit`, embed it, and componentise against the preview1 reactor
/// adapter (`$LYRIC_WASI_ADAPTER`).
func buildComponent(
  corePath: in String,
  outputPath: in String,
  pkgs: in List[ComponentPkg],
  version: in String,
  world: in String,
  witOut: in String,
  jsBindings: in Bool,
): Bool {
  val adapter = Environment.getVarOrDefault("LYRIC_WASI_ADAPTER", "")
  if adapter.length == 0 or not File.fileExists(adapter) {
    Console.error(
      "error[N0016]: a component build needs the WASI preview1 reactor adapter; set $LYRIC_WASI_ADAPTER to wasi_snapshot_preview1.reactor.wasm (docs/35 section 5.1)"
    )
    return false
  }
  val stem = wasmGlueStem(outputPath)
  val witPath = if witOut.length > 0 { witOut } else { stem + ".wit" }
  if witOut.length > 0 {
    // A failure here surfaces as the N0013 write error below, with the OS reason.
    match File.createDir(Path.dirname(witOut)) {
      case Ok(_) -> ()
      case Err(_) -> ()
    }
  }
  match File.writeText(witPath, renderWit(pkgs, version, world)) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0013]: cannot write the WIT file " + witPath + ": " + IOError.message(e))
      return false
    }
  }
  val embedded = stem + ".embedded.wasm"
  val embedArgs: List[String] = newList()
  embedArgs.add("component")
  embedArgs.add("embed")
  embedArgs.add(witPath)
  embedArgs.add(corePath)
  embedArgs.add("--world")
  embedArgs.add(witWorldName(pkgs, world))
  embedArgs.add("-o")
  embedArgs.add(embedded)
  if not runWasmTools(embedArgs, "embedding the WIT") {
    return false
  }
  val newArgs: List[String] = newList()
  newArgs.add("component")
  newArgs.add("new")
  newArgs.add(embedded)
  newArgs.add("--adapt")
  newArgs.add("wasi_snapshot_preview1=" + adapter)
  newArgs.add("-o")
  newArgs.add(outputPath)
  val ok = runWasmTools(newArgs, "componentising the module")
  match File.deleteFile(embedded) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
  if ok and jsBindings {
    return transpileBindings(outputPath, stem + "-js", pkgs, version)
  }
  ok
}

/// `$JCO`, else `jco` on `PATH`.
func findJco(): String {
  val env = Environment.getVarOrDefault("JCO", "")
  if env.length > 0 {
    return env
  }
  "jco"
}

/// `--js-bindings`: transpile the component at `componentPath` with `jco` into
/// `outDir`, mapping every host import to the JavaScript module that satisfies it
/// (`jcoMapArgs`).  False (after printing `N0022`) when `jco` is missing or fails.
func transpileBindings(
  componentPath: in String, outDir: in String, pkgs: in List[ComponentPkg], version: in String
): Bool {
  val args: List[String] = newList()
  args.add("transpile")
  args.add(componentPath)
  args.add("-o")
  args.add(outDir)
  for a in jcoMapArgs(pkgs, version) {
    args.add(a)
  }
  match Process.runCapture(findJco(), args, 300000) {
    case Ok(res) -> {
      if res.exitCode != 0 {
        Console.error("error[N0022]: jco transpile failed:")
        Console.error(res.stderr)
        return false
      }
      true
    }
    case Err(e) -> {
      Console.error(
        "error[N0022]: --js-bindings needs jco (" + findJco() + "); install @bytecodealliance/jco or point $JCO at it (" + e +
          ")"
      )
      false
    }
  }
}

/// The runtime helpers the generated glue calls (`lyric-rt/src/lyric_wasm.c`).
/// They are unreferenced by Lyric code, so each one both forces its archive
/// member into the link (`--undefined`) and is exported by name.
func wasmGlueHelperSymbols(): List[String] {
  val names: List[String] = newList()
  names.add("lyric_wasm_abi_version")
  names.add("lyric_wasm_alloc")
  names.add("lyric_wasm_free")
  names.add("lyric_wasm_string_new")
  names.add("lyric_wasm_string_len")
  names.add("lyric_wasm_string_data")
  names.add("lyric_wasm_retain")
  names.add("lyric_wasm_release")
  names
}

/// Link flags for `--shape module` (docs/35 §4): a reactor module (no `_start`;
/// the glue calls `_initialize`, then exports), a 1 MiB shadow stack, the glue
/// helpers, and every exported `pub func`, plus `__main_argc_argv` when the
/// program has a `main`.
func appendWasmModuleLinkArgs(clangArgs: in List[String], set: in WasmExportSet, stack: in String): Unit {
  clangArgs.add("-mexec-model=reactor")
  clangArgs.add("-Wl,-z,stack-size=" + stack)
  val helpers = wasmGlueHelperSymbols()
  var hi = 0
  while hi < helpers.count {
    clangArgs.add("-Wl,--undefined=" + helpers[hi])
    clangArgs.add("-Wl,--export=" + helpers[hi])
    hi = hi + 1
  }
  var ei = 0
  var anyAsync = false
  while ei < set.exports.count {
    clangArgs.add("-Wl,--export=" + set.exports[ei].wasmName)
    if set.exports[ei].isAsync {
      anyAsync = true
    }
    ei = ei + 1
  }
  // An async export, or a host import returning a `Task[T]`, needs the scheduler
  // entry and the task accessors the glue polls with; a module with neither never
  // links the scheduler.  A host import also needs the helpers that finish the
  // pending task it hands back.
  var anyAsyncImport = false
  for imp in set.imports {
    if Str.startsWith(imp.ret, "Task:") {
      anyAsyncImport = true
    }
  }
  if anyAsync or anyAsyncImport {
    val asyncHelpers: List[String] = newList()
    asyncHelpers.add("lyric_wasm_poll")
    asyncHelpers.add("lyric_task_is_complete")
    asyncHelpers.add("lyric_task_result")
    if anyAsyncImport {
      asyncHelpers.add("lyric_wasm_host_task_new")
      asyncHelpers.add("lyric_wasm_host_finish_i32")
      asyncHelpers.add("lyric_wasm_host_finish_i64")
      asyncHelpers.add("lyric_wasm_host_finish_f32")
      asyncHelpers.add("lyric_wasm_host_finish_f64")
      asyncHelpers.add("lyric_wasm_host_finish_string")
      asyncHelpers.add("lyric_wasm_host_fail")
    }
    var ai = 0
    while ai < asyncHelpers.count {
      clangArgs.add("-Wl,--undefined=" + asyncHelpers[ai])
      clangArgs.add("-Wl,--export=" + asyncHelpers[ai])
      ai = ai + 1
    }
  }
  if set.hasMain {
    clangArgs.add("-Wl,--export=__main_argc_argv")
  }
}

/// `<output minus .wasm>` — the stem the glue `.js` and `.d.ts` share.
func wasmGlueStem(outputPath: in String): String {
  if Str.endsWith(outputPath, ".wasm") {
    return Str.substring(outputPath, 0, outputPath.length - 5)
  }
  outputPath
}

/// Write `<stem>.js` and `<stem>.d.ts` next to the module and print the
/// `W0040` notes for `pub func`s the glue cannot export.
func writeWasmGlue(outputPath: in String, set: in WasmExportSet): Bool {
  var ni = 0
  while ni < set.notes.count {
    Console.error(set.notes[ni])
    ni = ni + 1
  }
  val stem = wasmGlueStem(outputPath)
  val wasmFile = Path.basename(outputPath)
  match File.writeText(stem + ".js", renderGlueModule(set, wasmFile)) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0013]: cannot write the JS glue " + stem + ".js: " + IOError.message(e))
      return false
    }
  }
  match File.writeText(stem + ".d.ts", renderGlueTypes(set)) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0013]: cannot write the TypeScript declarations " + stem + ".d.ts: " + IOError.message(e))
      return false
    }
  }
  true
}

func paramHasDefault(p: in Param): Bool {
  match p.dflt {
    case Some(_) -> true
    case None -> false
  }
}

func registerFileFns(
  f: in SourceFile, canonical: in Map[String, String], bareTrailing: in Map[String, List[String]]
): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  var i = 0
  while i < f.items.count {
    match f.items[i].kind {
      case IFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        addKey(canonical, id, id)
        addKey(canonical, decl.name + "/" + decl.params.count.toString(), id)
        registerBareTrailingSegment(bareTrailing, decl.name, decl.params.count, id)
        // A plain function name two packages both declare (`Std.Json.parseJson`
        // and `Std.Yaml.parseJson`): the walk marks every candidate in the
        // caller's import closure reachable, so codegen's import-aware
        // resolution has the right one to pick.
        if lastDotIndex(decl.name) < 0 {
          registerBareName(bareTrailing, decl.name, decl.params.count, id)
        }
        // A call that leaves out trailing defaulted arguments names fewer
        // arguments than the declaration has (the codegen fills the rest
        // from the declaration), so the shorter arities reach it too.
        var shorter = decl.params.count - 1
        while shorter >= 0 and paramHasDefault(decl.params[shorter]) {
          addKey(canonical, pkg + "." + decl.name + "/" + shorter.toString(), id)
          addKey(canonical, decl.name + "/" + shorter.toString(), id)
          registerBareTrailingSegment(bareTrailing, decl.name, shorter, id)
          if lastDotIndex(decl.name) < 0 {
            registerBareName(bareTrailing, decl.name, shorter, id)
          }
          shorter = shorter - 1
        }
      }
      case IExternFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        addKey(canonical, id, id)
        addKey(canonical, decl.name + "/" + decl.params.count.toString(), id)
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// An extension-method-style declaration (`func Identity.rawHandle(...)`)
// registers under its full `TypeName.methodName` compound name above, but
// a UFCS call on a VALUE receiver (`cfg.identity.rawHandle()`) parses as
// `EMember` whose receiver is itself a value expression, not a bare type
// path — `callKeyOf` can't construct "Identity.rawHandle" from that shape
// (the receiver's static type isn't known at this syntax-only reachability
// stage), so `collectCallKeys` falls back to a bare member-name-only key
// ("rawHandle/1"). Index that trailing segment here too so the fallback
// resolves. This is a SEPARATE, multi-valued map from `canonical` (not
// merged into its single-target `addKey` scheme): two different types in
// the same bundle can both declare a same-named/same-arity extension
// method (e.g. `Std.Tls`'s OWN `Certificate.rawHandle`/`Identity.rawHandle`
// both trail to "rawHandle/1") — `canonical`'s first-write-wins `addKey`
// would silently pick only ONE of them, permanently shadowing the other
// under this ambiguous key. A `List[String]` target lets the walker mark
// EVERY same-named/arity candidate reachable instead: over-inclusive, but
// never under-inclusive, the same bare-name fallback philosophy
// `Lyric.LlvmCodegen.lowerUfcsCall`'s own resolution order already relies
// on for its OWN (unambiguous, single-target) bare-name lookup.
func registerBareTrailingSegment(
  bareTrailing: in Map[String, List[String]],
  name: in String,
  arity: in Int,
  id: in String,
): Unit {
  val dotIdx = lastDotIndex(name)
  if dotIdx >= 0 {
    val trailing = Str.substring(name, dotIdx + 1, name.length - dotIdx - 1) + "/" + arity.toString()
    match mapGet(bareTrailing, trailing) {
      case Some(targets) -> targets.add(id)
      case None -> {
        val targets: List[String] = newList()
        targets.add(id)
        bareTrailing.add(trailing, targets)
      }
    }
  }
}

func registerBareName(bareTrailing: in Map[String, List[String]], name: in String, arity: in Int, id: in String): Unit {
  val key = "=" + name + "/" + arity.toString()
  match mapGet(bareTrailing, key) {
    case Some(targets) -> targets.add(id)
    case None -> {
      val targets: List[String] = newList()
      targets.add(id)
      bareTrailing.add(key, targets)
    }
  }
}

func addKey(m: in Map[String, String], k: in String, v: in String): Unit {
  if not m.containsKey(k) {
    m.add(k, v)
  }
}

/// A bundled package's `impl <Iface> for <Record>` blocks, indexed by the
/// implementing record's package-qualified name.  The impl's vtable references
/// every one of its methods, so a bundled impl is lowered whole, and only when
/// a value of its record type can exist: when reachable code constructs the
/// record (`implTypeSeen`).  An interface-typed value is always built from an
/// implementing record, so no construction means no vtable is ever read.
record BundledImpl {
  pkg: String
  methods: List[FunctionDecl]
}

func implMarker(pkg: in String, recordName: in String): String {
  "impl:" + pkg + "." + recordName
}

/// Index `f`'s non-generic impl blocks by implementing record.
func indexBundledImpls(f: in SourceFile, idx: in Map[String, BundledImpl]): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  for item in f.items {
    match item.kind {
      case IImpl(decl) -> {
        match implTargetRecordName(decl.target, pkg) {
          case Some(recordName) -> {
            val key = pkg + "." + recordName
            val methods: List[FunctionDecl] = match mapGet(idx, key) {
              case Some(existing) -> existing.methods
              case None -> {
                val fresh: List[FunctionDecl] = newList()
                idx.add(key, BundledImpl(pkg = pkg, methods = fresh))
                fresh
              }
            }
            collectImplMethods(pkg, decl, methods)
          }
          case None -> {
          }
        }
      }
      case _ -> {
      }
    }
  }
}

/// A call key names a bundled record with impls: mark its impl reachable and
/// seed the impl's methods so the walk follows their callees.
///
/// The record is named as the caller wrote it: unqualified in its own
/// package, fully qualified (`Std.Plugin.GrantAllRequested()`), or, from
/// another package, unqualified or through an import alias
/// (`GrantAllRequested()`, `P.GrantAllRequested()`).  The last two resolve
/// against the caller's direct imports, as the type checker resolved them;
/// aliases are not recorded here, so a qualified name also tries its last
/// segment in every directly imported package (over-inclusion only lowers
/// an impl no value reaches).
func noteConstructedImplType(
  callKey: in String,
  curPkg: in String,
  implTypes: in Map[String, BundledImpl],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
  pkgImports: in Map[String, List[String]],
): Unit {
  // A call key is `<callee path>/<argument count>`.
  val slash = Str.indexOfRaw(callKey, "/")
  val key = if slash > 0 { Str.substring(callKey, 0, slash) } else { callKey }
  if curPkg.length > 0 and implTypes.containsKey(curPkg + "." + key) {
    markBundledImpl(curPkg + "." + key, implTypes, bodyIndex, pkgOfId, reachable, fnWorklist)
    return
  }
  if implTypes.containsKey(key) {
    markBundledImpl(key, implTypes, bodyIndex, pkgOfId, reachable, fnWorklist)
    return
  }
  val segs = Str.split(key, ".")
  val bare = segs[segs.length - 1]
  if bare.length == 0 {
    return
  }
  match mapGet(pkgImports, curPkg) {
    case Some(direct) -> {
      for dp in direct {
        if implTypes.containsKey(dp + "." + bare) {
          markBundledImpl(dp + "." + bare, implTypes, bodyIndex, pkgOfId, reachable, fnWorklist)
        }
      }
    }
    case None -> {
    }
  }
}

/// Mark bundled impl `implKey` (`<pkg>.<Record>`) reachable, once, and seed
/// its methods.
func markBundledImpl(
  implKey: in String,
  implTypes: in Map[String, BundledImpl],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
): Unit {
  if reachable.containsKey("impl:" + implKey) {
    return
  }
  reachable.add("impl:" + implKey, true)
  match mapGet(implTypes, implKey) {
    case Some(bi) -> seedMethodList(bi.pkg, bi.methods, bodyIndex, pkgOfId, reachable, fnWorklist)
    case None -> {
    }
  }
}

// An own package's `impl`, record and protected-type method bodies are lowered whole (`unitOf`'s
// `collectImplMethods`), so what they call must be reachable too: index each
// method under its lowered name and seed the walk with it. Without this a
// stdlib function called only from an impl method (`Std.HttpServer.nextContext`
// from an accept loop's `step`) never reaches the bundle.
func seedImplMethods(
  f: in SourceFile,
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  for item in f.items {
    match item.kind {
      case IImpl(decl) -> {
        val methods: List[FunctionDecl] = newList()
        collectImplMethods(pkg, decl, methods)
        seedMethodList(pkg, methods, bodyIndex, pkgOfId, reachable, fnWorklist)
      }
      case IRecord(decl) -> {
        val methods: List[FunctionDecl] = newList()
        collectRecordMethods(pkg, decl, methods)
        seedMethodList(pkg, methods, bodyIndex, pkgOfId, reachable, fnWorklist)
        seedGenericRecordBodies(pkg, decl, bodyIndex, pkgOfId, reachable, fnWorklist)
      }
      case IExposedRec(decl) -> {
        val methods: List[FunctionDecl] = newList()
        collectRecordMethods(pkg, decl, methods)
        seedMethodList(pkg, methods, bodyIndex, pkgOfId, reachable, fnWorklist)
        seedGenericRecordBodies(pkg, decl, bodyIndex, pkgOfId, reachable, fnWorklist)
      }
      case IProtected(decl) -> {
        val methods: List[FunctionDecl] = newList()
        collectProtectedMethods(pkg, decl, methods)
        seedMethodList(pkg, methods, bodyIndex, pkgOfId, reachable, fnWorklist)
      }
      case _ -> ()
    }
  }
}

/// The call keys of the field defaults of a package's records, opaque types
/// and protected types, as keys the walk has yet to resolve
/// (`PruneIndex.pending`), in the package that declares them.  A default is
/// no function's body, so nothing else traces it: `retry: RetryPolicy =
/// standardRetry()` left `standardRetry`, a dependency's function, out of the
/// build unless something else called it (#9136).  For a fully lowered
/// package and for the bundled standard library, whose types register whole:
/// any package may construct one, so their defaults are always live.  A
/// dependency's wait with their type instead (`PruneIndex.typeInits`).
func seedFieldDefaults(f: in SourceFile, prune: in PruneIndex): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  for item in f.items {
    match item.kind {
      case IRecord(decl) -> recordDefaultRootKeys(pkg, decl, prune.pending)
      case IExposedRec(decl) -> recordDefaultRootKeys(pkg, decl, prune.pending)
      case IOpaque(decl) -> opaqueDefaultRootKeys(pkg, decl, prune.pending)
      case IProtected(decl) -> {
        for m in decl.members {
          match m {
            case PMField(pf) -> {
              match pf {
                case PFVar(_, _, init, _, _, _) -> optExprRootKeys(init, pkg, prune.pending)
                case PFLet(_, _, init, _, _, _) -> optExprRootKeys(init, pkg, prune.pending)
                case PFImmutable(field) -> optExprRootKeys(field.dflt, pkg, prune.pending)
              }
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
}

func opaqueDefaultRootKeys(pkg: in String, decl: in OpaqueTypeDecl, dest: in List[RootKey]): Unit {
  for m in decl.members {
    match m {
      case OMField(fd) -> optExprRootKeys(fd.dflt, pkg, dest)
      case _ -> ()
    }
  }
}

func recordDefaultRootKeys(pkg: in String, decl: in RecordDecl, dest: in List[RootKey]): Unit {
  for m in decl.members {
    match m {
      case RMField(fd) -> optExprRootKeys(fd.dflt, pkg, dest)
      case _ -> ()
    }
  }
}

/// The methods of a generic record are not lowered as members (the codegen
/// instantiates them), so `collectRecordMethods` leaves them out; a stdlib
/// generic one of them calls (`isSome(self.v)`) must still be linked (#8301).
func seedGenericRecordBodies(
  pkg: in String,
  decl: in RecordDecl,
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
): Unit {
  match decl.generics {
    case Some(_) -> {
      val fns: List[FunctionDecl] = newList()
      for m in decl.members {
        match m {
          case RMFunc(fn) -> fns.add(fn)
          case _ -> ()
        }
      }
      seedGenericMemberBodies(pkg, decl.name, fns, bodyIndex, pkgOfId, reachable, fnWorklist)
    }
    case None -> ()
  }
}

/// Seed `fns` as reachable bodies under ids that cannot collide with a real
/// function's, named by their owner and source position.
func seedGenericMemberBodies(
  pkg: in String,
  owner: in String,
  fns: in List[FunctionDecl],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
): Unit {
  val renamed: List[FunctionDecl] = newList()
  for fn in fns {
    renamed.add(fn.copy(name = owner + "." + fn.name + "@" + spanTag(fn.span)))
  }
  seedMethodList(pkg, renamed, bodyIndex, pkgOfId, reachable, fnWorklist)
}

/// Reachability of a dependency package's record and protected-type code
/// (#8429).  A dependency package is lowered by reachability, not in full, so
/// its record methods and protected types are pruned like its plain functions.
/// A method call names its receiver's static type, which this syntax-only walk
/// does not know, so a type's members are one group: the group is live as soon
/// as any call key ends in the name of one of its methods (over-inclusive
/// across same-named methods of other types, never under-inclusive) or, for a
/// protected type, a call constructs it.  A live group lowers every member, so
/// a sibling call inside a method body needs no resolution of its own.
///
/// Code that runs without a function around it is found lazily as well: a
/// field default and an invariant run when the record is constructed, a module
/// `val` initializer when the `val` is read, and the body of a generic member
/// when the type is used.  Their call keys wait in `pending` until the walk
/// reaches the construction or the read.
record PruneIndex {
  /// Method name to the groups declaring a method of that name.
  methodGroups: Map[String, List[String]]
  /// Record or protected-type name to its groups: a call that constructs it.
  ctorGroups: Map[String, List[String]]
  /// Protected-type name to its groups: constructing one needs its members.
  protectedCtors: Map[String, List[String]]
  /// Group id (`<Pkg>.<Type>`) to the lowered ids of the type's members.
  members: Map[String, List[String]]
  /// Group id to the call keys of its field defaults, invariants and generic
  /// member bodies.
  typeInits: Map[String, List[RootKey]]
  /// Module `val` name to the call keys of its initializer.
  valInits: Map[String, List[RootKey]]
  /// Function name to the ids of the dependency functions of that name: a
  /// function named as a value (`val cb = onEvent`) is not a call.
  fnByName: Map[String, List[String]]
  /// Group id to its declaring package.
  groupPkgs: Map[String, String]
  /// The dependency packages (the ones this index prunes).
  depPkgs: Map[String, Bool]
  /// Function id to the checker's receiver classes of its file
  /// (`SymbolTable.memberRecvClasses`), keyed by receiver span (#8413).
  recvOfId: Map[String, Map[String, String]]
  /// Bare names of the nominal types (records, unions, enums, opaque,
  /// distinct, protected) the bundle declares, plus the built-in value types.
  nominal: Map[String, Bool]
  /// Package to the packages it re-exports whole (`pub use P`), for a call
  /// written through a facade (`Lib.configFromEnv` for `Lib.Client`'s).
  reexports: Map[String, List[String]]
  /// Call keys that became live and the walk has yet to resolve.
  pending: List[RootKey]
}

/// A call key found outside any function body and the package it was written in.
record RootKey {
  key: String
  pkg: String
}

func emptyPruneIndex(): PruneIndex {
  PruneIndex(
    methodGroups = newMap(),
    ctorGroups = newMap(),
    protectedCtors = newMap(),
    members = newMap(),
    typeInits = newMap(),
    valInits = newMap(),
    fnByName = newMap(),
    groupPkgs = newMap(),
    depPkgs = newMap(),
    recvOfId = newMap(),
    nominal = builtinNominalNames(),
    reexports = newMap(),
    pending = newList()
  )
}

func noRecvClasses(): Map[String, String] {
  val m: Map[String, String] = newMap()
  m
}

func builtinNominalNames(): Map[String, Bool] {
  val m: Map[String, Bool] = newMap()
  for n in ["String", "Int", "Long", "Short", "Byte", "Bool", "Char", "Float", "Double", "UInt", "ULong", "Unit", "List", "Map", "Set"] {
    m.add(n, true)
  }
  m
}

/// Whether a candidate `id` (a function the walk could mark reachable by name)
/// can be what a call on a receiver of class `cls` (`Pkg.Type`) names (#8413):
/// a dot-named function `Type.m` must be the receiver's own type's, and a free
/// function must take that type (or a type that is not a nominal one, such as
/// an interface, alias or type parameter) as its first parameter.  A candidate
/// this cannot classify is kept.
func candidateAcceptsClass(
  id: in String,
  cls: in String,
  bodyIndex: in Map[String, FunctionDecl],
  nominal: in Map[String, Bool],
): Bool {
  val decl = match mapGet(bodyIndex, id) { case Some(d) -> d; case None -> return true }
  val clsDot = lastDotIndex(cls)
  val clsBare = if clsDot >= 0 { Str.substring(cls, clsDot + 1, cls.length - clsDot - 1) } else { cls }
  val nameDot = lastDotIndex(decl.name)
  if nameDot >= 0 {
    val prefix = Str.substring(decl.name, 0, nameDot)
    val pd = lastDotIndex(prefix)
    val prefixBare = if pd >= 0 { Str.substring(prefix, pd + 1, prefix.length - pd - 1) } else { prefix }
    return prefixBare == clsBare or not nominal.containsKey(prefixBare)
  }
  if decl.params.count == 0 {
    return true
  }
  val head = match decl.params[0].ty.kind {
    case TRef(path) -> path.segments[path.segments.count - 1]
    case TGenericApp(h, _) -> h.segments[h.segments.count - 1]
    case _ -> return true
  }
  head == clsBare or not nominal.containsKey(head)
}

func addToGroupList(m: in Map[String, List[String]], name: in String, gid: in String): Unit {
  match mapGet(m, name) {
    case Some(existing) -> existing.add(gid)
    case None -> {
      val fresh: List[String] = newList()
      fresh.add(gid)
      m.add(name, fresh)
    }
  }
}

func addToKeyList(m: in Map[String, List[RootKey]], name: in String, keys: in List[RootKey]): Unit {
  match mapGet(m, name) {
    case Some(existing) -> {
      for k in keys {
        existing.add(k)
      }
    }
    case None -> {
      val fresh: List[RootKey] = newList()
      for k in keys {
        fresh.add(k)
      }
      m.add(name, fresh)
    }
  }
}

/// The text after the last `.` of a call key's path (the key is
/// `<callee path>/<argument count>`).
func callKeyLastSegment(callKey: in String): String {
  val slash = Str.indexOfRaw(callKey, "/")
  val path = if slash > 0 { Str.substring(callKey, 0, slash) } else { callKey }
  val dot = lastDotIndex(path)
  if dot >= 0 {
    Str.substring(path, dot + 1, path.length - dot - 1)
  } else {
    path
  }
}

/// Whether code in `curPkg` can name something declared in `pkg`: the type
/// checker needs the import, so a candidate outside the caller's import
/// closure is another package's same-named declaration.  An unknown caller
/// (`curPkg` empty) matches everything.
func inCallerScope(pkg: in String, curPkg: in String, closure: in Map[String, Bool]): Bool {
  curPkg.length == 0 or pkg == curPkg or closure.containsKey(pkg)
}

func groupInScope(gid: in String, prune: in PruneIndex, curPkg: in String, closure: in Map[String, Bool]): Bool {
  match mapGet(prune.groupPkgs, gid) {
    case Some(p) -> inCallerScope(p, curPkg, closure)
    case None -> true
  }
}

/// A type is constructed or used: what runs with it becomes live, once.
func liveTypeInits(gid: in String, prune: in PruneIndex, reachable: in Map[String, Bool]): Unit {
  val marker = "init:" + gid
  if reachable.containsKey(marker) {
    return
  }
  reachable.add(marker, true)
  match mapGet(prune.typeInits, gid) {
    case Some(keys) -> {
      for k in keys {
        prune.pending.add(k)
      }
    }
    case None -> {
    }
  }
}

func touchPrunedGroup(
  gid: in String, prune: in PruneIndex, reachable: in Map[String, Bool], fnWorklist: in List[String]
): Unit {
  liveTypeInits(gid, prune, reachable)
  val marker = "grp:" + gid
  if reachable.containsKey(marker) {
    return
  }
  reachable.add(marker, true)
  match mapGet(prune.members, gid) {
    case Some(ids) -> {
      for id in ids {
        if not reachable.containsKey(id) {
          reachable.add(id, true)
          fnWorklist.add(id)
        }
      }
    }
    case None -> {
    }
  }
}

func touchPrunedTypeGroups(
  callKey: in String,
  recvCls: in String,
  prune: in PruneIndex,
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
  curPkg: in String,
  closure: in Map[String, Bool],
): Unit {
  val last = callKeyLastSegment(callKey)
  match mapGet(prune.methodGroups, last) {
    case Some(gids) -> {
      for gid in gids {
        if groupInScope(gid, prune, curPkg, closure) and (recvCls.length == 0 or gid == recvCls) {
          touchPrunedGroup(gid, prune, reachable, fnWorklist)
        }
      }
    }
    case None -> {
    }
  }
  match mapGet(prune.ctorGroups, last) {
    case Some(gids) -> {
      for gid in gids {
        if groupInScope(gid, prune, curPkg, closure) {
          liveTypeInits(gid, prune, reachable)
        }
      }
    }
    case None -> {
    }
  }
  match mapGet(prune.protectedCtors, last) {
    case Some(gids) -> {
      for gid in gids {
        if groupInScope(gid, prune, curPkg, closure) {
          touchPrunedGroup(gid, prune, reachable, fnWorklist)
        }
      }
    }
    case None -> {
    }
  }
}

/// A body names a value (`v:<name>` from `collectCallKeys`): when a dependency
/// module `val` has that name, its initializer runs, and a dependency function
/// of that name may be the function value.
func touchPrunedVal(
  valKey: in String,
  prune: in PruneIndex,
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
  pkgOfId: in Map[String, String],
  curPkg: in String,
  closure: in Map[String, Bool],
): Unit {
  val name = Str.substring(valKey, 2, valKey.length - 2)
  match mapGet(prune.fnByName, name) {
    case Some(ids) -> {
      for id in ids {
        val idPkg = match mapGet(pkgOfId, id) { case Some(p) -> p; case None -> "" }
        if inCallerScope(idPkg, curPkg, closure) and not reachable.containsKey(id) {
          reachable.add(id, true)
          fnWorklist.add(id)
        }
      }
    }
    case None -> {
    }
  }
  match mapGet(prune.valInits, name) {
    case Some(keys) -> {
      for k in keys {
        val marker = "val:" + k.pkg + "." + name
        if inCallerScope(k.pkg, curPkg, closure) and not reachable.containsKey(marker) {
          reachable.add(marker, true)
          for vk in keys {
            if vk.pkg == k.pkg {
              prune.pending.add(vk)
            }
          }
        }
      }
    }
    case None -> {
    }
  }
}

func exprRootKeys(e: in Expr, pkg: in String, dest: in List[RootKey]): Unit {
  val keys: List[String] = newList()
  collectCallKeys(e, keys, noRecvClasses())
  for k in keys {
    dest.add(RootKey(key = k, pkg = pkg))
  }
}

func optExprRootKeys(e: in Option[Expr], pkg: in String, dest: in List[RootKey]): Unit {
  match e {
    case Some(ex) -> exprRootKeys(ex, pkg, dest)
    case None -> {
    }
  }
}

func fnRootKeys(fn: in FunctionDecl, pkg: in String, dest: in List[RootKey]): Unit {
  val keys: List[String] = newList()
  collectFnBodyKeys(fn, keys, noRecvClasses())
  for k in keys {
    dest.add(RootKey(key = k, pkg = pkg))
  }
}

func bodyRootKeys(body: in FunctionBody, pkg: in String, dest: in List[RootKey]): Unit {
  val keys: List[String] = newList()
  match body {
    case FBExpr(ex) -> collectCallKeys(ex, keys, noRecvClasses())
    case FBBlock(b) -> collectBlockKeys(b, keys, noRecvClasses())
  }
  for k in keys {
    dest.add(RootKey(key = k, pkg = pkg))
  }
}

func registerPrunedGroup(
  pkg: in String,
  typeName: in String,
  methods: in List[FunctionDecl],
  idx: in PruneIndex,
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
): String {
  val gid = pkg + "." + typeName
  val ids: List[String] = newList()
  for fn in methods {
    val id = pkg + "." + fn.name + "/" + fn.params.count.toString()
    if not bodyIndex.containsKey(id) {
      bodyIndex.add(id, fn)
      pkgOfId.add(id, pkg)
    }
    ids.add(id)
  }
  idx.members.add(gid, ids)
  idx.groupPkgs.add(gid, pkg)
  addToGroupList(idx.ctorGroups, typeName, gid)
  gid
}

/// Index a dependency file's code that is not a plain function: the member
/// groups of its record and protected types and what runs without a function
/// around it (see `PruneIndex`).
func indexPrunedFile(
  f: in SourceFile,
  idx: in PruneIndex,
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  idx.depPkgs.add(pkg, true)
  for item in f.items {
    match item.kind {
      case IFunc(decl) -> addToGroupList(
        idx.fnByName,
        decl.name,
        pkg + "." + decl.name + "/" + decl.params.count.toString()
      )
      case IExternFunc(decl) -> addToGroupList(
        idx.fnByName,
        decl.name,
        pkg + "." + decl.name + "/" + decl.params.count.toString()
      )
      case IRecord(decl) -> indexPrunedRecord(pkg, decl, idx, bodyIndex, pkgOfId)
      case IExposedRec(decl) -> indexPrunedRecord(pkg, decl, idx, bodyIndex, pkgOfId)
      case IProtected(decl) -> {
        val methods: List[FunctionDecl] = newList()
        collectProtectedMethods(pkg, decl, methods)
        val gid = registerPrunedGroup(pkg, decl.name, methods, idx, bodyIndex, pkgOfId)
        addToGroupList(idx.protectedCtors, decl.name, gid)
        // A generic type is instantiated by the codegen, which lowers its
        // member bodies without a function id to find them by, so what they
        // call waits with the type.
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        val keys: List[RootKey] = newList()
        for m in decl.members {
          match m {
            case PMEntry(ed) -> {
              addToGroupList(idx.methodGroups, ed.name, gid)
              if isGeneric {
                bodyRootKeys(ed.body, pkg, keys)
              }
            }
            case PMFunc(fn) -> {
              addToGroupList(idx.methodGroups, fn.name, gid)
              if isGeneric {
                fnRootKeys(fn, pkg, keys)
              }
            }
            case PMInvariant(inv) -> exprRootKeys(inv.expr, pkg, keys)
            case PMField(pf) -> {
              match pf {
                case PFVar(_, _, init, _, _, _) -> optExprRootKeys(init, pkg, keys)
                case PFLet(_, _, init, _, _, _) -> optExprRootKeys(init, pkg, keys)
                case PFImmutable(field) -> optExprRootKeys(field.dflt, pkg, keys)
              }
            }
          }
        }
        addToKeyList(idx.typeInits, gid, keys)
      }
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(vn, _) -> {
            val keys: List[RootKey] = newList()
            exprRootKeys(decl.init, pkg, keys)
            addToKeyList(idx.valInits, vn, keys)
          }
          case _ -> {
          }
        }
      }
      case IConst(decl) -> {
        val keys: List[RootKey] = newList()
        exprRootKeys(decl.init, pkg, keys)
        addToKeyList(idx.valInits, decl.name, keys)
      }
      // An opaque type is not a pruned group: its field defaults stay live.
      case IOpaque(decl) -> opaqueDefaultRootKeys(pkg, decl, idx.pending)
      case IImpl(decl) -> {
        // A generic impl is instantiated by the codegen, and a method with
        // type parameters of its own is specialised per call, so neither is
        // a member of the lowered impl: what they call stays live.
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        for m in decl.members {
          match m {
            case IMplFunc(fn) -> {
              val ownGeneric = match fn.generics { case Some(_) -> true; case None -> false }
              if isGeneric or ownGeneric {
                fnRootKeys(fn, pkg, idx.pending)
              }
            }
            case IMplAssoc(_) -> {
            }
          }
        }
      }
      case _ -> {
      }
    }
  }
}

func indexPrunedRecord(
  pkg: in String,
  decl: in RecordDecl,
  idx: in PruneIndex,
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
): Unit {
  val methods: List[FunctionDecl] = newList()
  collectRecordMethods(pkg, decl, methods)
  val gid = registerPrunedGroup(pkg, decl.name, methods, idx, bodyIndex, pkgOfId)
  val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
  val keys: List[RootKey] = newList()
  for m in decl.members {
    match m {
      case RMFunc(fn) -> {
        addToGroupList(idx.methodGroups, fn.name, gid)
        if isGeneric {
          fnRootKeys(fn, pkg, keys)
        }
      }
      case RMInvariant(inv) -> exprRootKeys(inv.expr, pkg, keys)
      case RMField(fd) -> optExprRootKeys(fd.dflt, pkg, keys)
    }
  }
  addToKeyList(idx.typeInits, gid, keys)
}

func seedMethodList(
  pkg: in String,
  methods: in List[FunctionDecl],
  bodyIndex: in Map[String, FunctionDecl],
  pkgOfId: in Map[String, String],
  reachable: in Map[String, Bool],
  fnWorklist: in List[String],
): Unit {
  for fn in methods {
    val id = pkg + "." + fn.name + "/" + fn.params.count.toString()
    if not bodyIndex.containsKey(id) {
      bodyIndex.add(id, fn)
      pkgOfId.add(id, pkg)
    }
    if not reachable.containsKey(id) {
      reachable.add(id, true)
      fnWorklist.add(id)
    }
  }
}

/// Record the receiver classes the checker produced for `f` against each of its
/// functions' ids, so the reachability walk narrows UFCS calls by receiver
/// type (#8413).
func indexFileRecvClasses(f: in SourceFile, recv: in Map[String, String], prune: in PruneIndex): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  for it in f.items {
    match it.kind {
      case IFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        if not prune.recvOfId.containsKey(id) {
          prune.recvOfId.add(id, recv)
        }
      }
      case _ -> ()
    }
  }
}

/// The bare names of the nominal types `f` declares.
func indexNominalNames(f: in SourceFile, nominal: in Map[String, Bool]): Unit {
  for it in f.items {
    match it.kind {
      case IRecord(d) -> addNominal(nominal, d.name)
      case IExposedRec(d) -> addNominal(nominal, d.name)
      case IUnion(d) -> addNominal(nominal, d.name)
      case IEnum(d) -> addNominal(nominal, d.name)
      case IDistinctType(d) -> addNominal(nominal, d.name)
      case IProtected(d) -> addNominal(nominal, d.name)
      case IOpaque(d) -> addNominal(nominal, d.name)
      case _ -> ()
    }
  }
}

func addNominal(nominal: in Map[String, Bool], name: in String): Unit {
  if not nominal.containsKey(name) {
    nominal.add(name, true)
  }
}

func indexFileFns(f: in SourceFile, bodyIndex: in Map[String, FunctionDecl], pkgOfId: in Map[String, String]): Unit {
  val pkg = dottedPath(f.packageDecl.path)
  var i = 0
  while i < f.items.count {
    match f.items[i].kind {
      case IFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        if not bodyIndex.containsKey(id) {
          bodyIndex.add(id, decl)
          pkgOfId.add(id, pkg)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// One package's codegen unit.  `lowerAll` (the user package) takes every
// function; bundled packages take only the reachable ones.  Extern
// funcs follow the same rule (an undeclared extern is never called).
// Type declarations (records/unions/enums/distincts) always collect —
// registration is cheap and other packages' signatures may reference
// them.  Record methods lower with the user package (D037 desugar);
// bundled-package record methods are a Phase N5 follow-up (calling one
// panics with a resolution message today).
//
// `isDep` marks a dependency package of the project (#8429): it is lowered by
// reachability like a bundled package (`lowerAll` false), but unlike the
// stdlib it has record methods, protected types and generic impls, which
// follow the member groups `indexPrunedFile` registered (`grp:<Pkg>.<Type>`).
func unitOf(
  f0: in SourceFile,
  reachable: in Map[String, Bool],
  lowerAll: in Bool,
  isDep: in Bool = false,
  tir: in List[LlvmTir.TirUnitInput] = newList(),
  typed: in Option[NativeDeclarations] = None,
): CodegenUnit {
  // A member body's bare field references as `self.<name>` (#8264), as
  // `unitOfFile` does; a no-op for a file the middle end processed.
  val noRecords: List[RecordDecl] = newList()
  val noCases: Map[String, Bool] = newMap()
  val f = SelfFields.resolveSelfFieldsInFile(f0, noRecords, noCases)
  val pkg = dottedPath(f.packageDecl.path)
  val fns: List[FunctionDecl] = newList()
  val externs: List[ExternFuncDecl] = newList()
  val nativeLibs: List[String] = newList()
  val wasmImports: List[WasmImportDecl] = newList()
  val records: List[RecordDecl] = newList()
  val opaqueNames: List[String] = newList()
  val nativeDtors: Map[String, String] = newMap()
  val eqByFields: List[String] = newList()
  val unions: List[UnionDecl] = newList()
  val enums: List[EnumDecl] = newList()
  val distincts: List[DistinctTypeDecl] = newList()
  val interfaces: List[InterfaceDecl] = newList()
  val impls: List[ImplDecl] = newList()
  val protecteds: List[ProtectedTypeDecl] = newList()
  val deadProtecteds: List[String] = newList()
  // Module-level `val`/`const` bindings (#5977 part 2): collected regardless of
  // `lowerAll` (like type declarations) so a reference from the user package to
  // a bundled package's const resolves via use-site inlining.
  val moduleVals: List[ModuleValDef] = newList()
  var i = 0
  while i < f.items.count {
    match f.items[i].kind {
      case IFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        if lowerAll or reachable.containsKey(id) {
          fns.add(decl)
        }
      }
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(vn, _) -> moduleVals.add(ModuleValDef(name = vn, init = decl.init, ty = decl.ty, pkg = pkg))
          case _ -> ()
        }
      }
      case IConst(decl) -> moduleVals.add(
        ModuleValDef(name = decl.name, init = decl.init, ty = Some(value = decl.ty), pkg = pkg)
      )
      case IExternFunc(decl) -> {
        val id = pkg + "." + decl.name + "/" + decl.params.count.toString()
        if lowerAll or reachable.containsKey(id) {
          externs.add(decl)
          addExternLibrary(nativeLibs, f.items[i].annotations)
          addWasmImport(wasmImports, decl.symbol, f.items[i].annotations)
        }
      }
      case IRecord(decl) -> {
        records.add(decl)
        if recordComparesByFieldsNative(decl, f.items[i].annotations) {
          eqByFields.add(decl.name)
        }
        if lowerAll or (isDep and reachable.containsKey("grp:" + pkg + "." + decl.name)) {
          collectRecordMethods(pkg, decl, fns)
        }
      }
      // Natively an exposed record is a record (`Lyric.LlvmCodegen`'s
      // single-package item walk).
      case IExposedRec(decl) -> {
        records.add(decl)
        if lowerAll or (isDep and reachable.containsKey("grp:" + pkg + "." + decl.name)) {
          collectRecordMethods(pkg, decl, fns)
        }
      }
      case IUnion(decl) -> unions.add(decl)
      case IEnum(decl) -> enums.add(decl)
      case IDistinctType(decl) -> distincts.add(decl)
      // Opaque types (#6234 part 1): reshaped into an equivalent
      // `RecordDecl` (`Lyric.LlvmCodegen.opaqueToRecordDecl`) so they share
      // every downstream record code path.  Always collected regardless of
      // `lowerAll`, like the other type declarations above — a bundled
      // stdlib package's opaque type (e.g. `Std.Tls.Certificate`) must
      // register even when none of its own functions are reachable, since a
      // reachable *user* function may still construct/read one.  A
      // body-less forward declaration has no fields to lower.
      case IOpaque(decl) -> {
        if decl.hasBody {
          records.add(opaqueToRecordDecl(decl))
          opaqueNames.add(decl.name)
          val dtorSym = nativeDtorOf(decl)
          if dtorSym.length > 0 {
            nativeDtors.add(decl.name, dtorSym)
          }
        }
      }
      // Interface + impl (N3.2).  An interface is only a box and vtable type,
      // so every package contributes its own, as it does records: another
      // package's signature may name it.  An impl lowers whole (its vtable
      // references each method), so a bundled package's impl is taken only
      // once reachable code constructs its record (`noteConstructedImplType`).
      case IInterface(decl) -> {
        interfaces.add(decl)
      }
      case IImpl(decl) -> {
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        val needed = not isGeneric and
          match implTargetRecordName(decl.target, pkg) {
            case Some(recordName) -> reachable.containsKey(implMarker(pkg, recordName))
            case None -> false
          }
        if lowerAll or needed or (isDep and isGeneric) {
          impls.add(decl)
          collectImplMethods(pkg, decl, fns)
        }
      }
      // Protected types (N3.4): gated on `lowerAll` like interfaces above —
      // native protected types are user-package only today.
      case IProtected(decl) -> {
        if lowerAll or (isDep and reachable.containsKey("grp:" + pkg + "." + decl.name)) {
          protecteds.add(decl)
          collectProtectedMethods(pkg, decl, fns)
        } else if isDep {
          protecteds.add(decl)
          deadProtecteds.add(decl.name)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  CodegenUnit(
    pkgName = pkg,
    fns = fns,
    externs = externs,
    nativeLibs = nativeLibs,
    wasmImports = wasmImports,
    records = records,
    opaqueNames = opaqueNames,
    nativeDtors = nativeDtors,
    eqByFields = eqByFields,
    unions = unions,
    enums = enums,
    distincts = distincts,
    interfaces = interfaces,
    impls = impls,
    protecteds = protecteds,
    moduleVals = moduleVals,
    importsStdString = fileImportsStdString(f),
    imports = fileImportPackages(f),
    reexports = collectReexportNames(f.imports),
    deadProtecteds = deadProtecteds,
    tir = tir,
    typeDecls = match typed { case Some(d) -> d.types; case None -> newList() },
    externFuncDecls = match typed { case Some(d) -> d.externFuncs; case None -> newList() },
    typedFuncs = match typed { case Some(d) -> d.funcs; case None -> newList() },
    typedImpls = match typed { case Some(d) -> d.impls; case None -> newList() },
    ifaceFuncs = match typed { case Some(d) -> d.ifaceFuncs; case None -> newList() },
    ifaceValues = match typed { case Some(d) -> d.ifaceValues; case None -> newList() },
    ifaceImpls = match typed { case Some(d) -> d.ifaceImpls; case None -> newList() }
  )
}

/// Whether `@library(lib)` names the C library or its maths half, which on
/// Windows are the Universal C Runtime every program already links (there is
/// no `c.lib` or `m.lib`).
func isWindowsCrtLibrary(lib: in String): Bool {
  lib == "c" or lib == "m"
}

/// `-l<stem>` for a macOS library file name `lib<stem>.dylib` / `.a` / `.tbd`; any other
/// name is passed through as an input file.
func macLibraryLinkArg(lib: in String): String {
  if Str.startsWith(lib, "lib") and (Str.endsWith(lib, ".dylib") or Str.endsWith(lib, ".a") or Str.endsWith(lib, ".tbd")) {
    val dot = Str.lastIndexOfRaw(lib, ".")
    "-l" + Str.substring(lib, 3, dot - 3)
  } else {
    lib
  }
}

/// The clang argument that links library `lib` (D158): a path is an input
/// file, a file name (`libm.so.6`) is `-l:<name>`, and a base name
/// (`webview`) is `-l<name>`.  On Windows a file name (`webview.lib`) is an
/// input file too, which the linker looks for in the `LIB` directories; the
/// MSVC linker has no `-l:` form.
func nativeLinkArg(lib: in String, isWindows: in Bool, isMac: in Bool = false): String {
  if Str.contains(lib, "/") or (isWindows and Str.contains(lib, "\\")) {
    lib
  } else if Str.contains(lib, ".") {
    if isWindows {
      lib
    } else if isMac {
      // Apple's linker has no `-l:<file>`: `libm.dylib` (or `.a`, `.tbd`) is `-lm`.
      macLibraryLinkArg(lib)
    } else {
      "-l:" + lib
    }
  } else {
    "-l" + lib
  }
}

// ── The prebuilt standard library (docs/76 §7, N-P2) ─────────────────────────
/// The environment override of the directory holding `<triple>/` subdirectories of a prebuilt standard library; the
/// default is `lib/native-std` beside the compiler.
val stdlibDirSwitch: String = "LYRIC_NATIVE_STDLIB_DIR"

/// The directory holding the prebuilt standard library for each triple, or "" when this install has none or the
/// standard library's sources were named explicitly (`LYRIC_STD_PATH`), which then wins.
func nativeStdlibRoot(): String {
  if Environment.getVarOrDefault("LYRIC_STD_PATH", "").length > 0 {
    return ""
  }
  val named = Environment.getVarOrDefault(stdlibDirSwitch, "")
  if named.length > 0 {
    return named
  }
  val installed = Path.join(Path.join(Environment.appBaseDirectory(), "lib"), "native-std")
  if File.dirExists(installed) {
    installed
  } else {
    ""
  }
}

/// The directory of the prebuilt standard library a build for `triple` with output `shape` uses, or "" when it
/// compiles the standard library from source: a shaped build that links no published library, or a triple with no
/// prebuilt set.
func nativeStdlibDirFor(triple: in String, shape: in String): String {
  if shape.length > 0 {
    return ""
  }
  var effTriple = normalizeNativeTriple(triple)
  if effTriple.length == 0 {
    effTriple = normalizeNativeTriple(detectHostTriple())
  }
  val root = nativeStdlibRoot()
  if root.length == 0 or effTriple.length == 0 {
    return ""
  }
  val dir = Path.join(root, nativeStdlibTriple(effTriple))
  if File.dirExists(dir) {
    dir
  } else {
    ""
  }
}

/// The compiler identity a build record of this compiler's standard library names.
func nativeCompilerId(): String {
  Ver.VERSION() + " " + Ver.BUILD_ID()
}

/// The packages of `stdlib` the build reaches, dependencies first: the program's own imports, `Std.Core` (the
/// implicit prelude), `Std.String` where `formatN` lowers to it, what the prebuilt libraries in `libraries` import,
/// and everything those import.
func stdlibClosureOf(
  stdlib: in List[PrebuiltPackage],
  ownFiles: in List[SourceFile],
  libraries: in List[PrebuiltPackage],
): List[PrebuiltPackage] {
  val byName: Map[String, PrebuiltPackage] = newMap()
  for p in stdlib {
    byName.add(p.name, p)
  }
  val work: List[String] = newList()
  work.add("Std.Core")
  for f in ownFiles {
    for im in f.imports {
      work.add(dottedPath(im.path))
    }
    if pipeUsesFormatBuiltin(f) {
      work.add("Std.String")
    }
  }
  for l in libraries {
    for n in l.buildRecord.imports {
      work.add(n)
    }
    for n in l.buildRecord.stdPackages {
      work.add(n)
    }
  }
  val result: List[PrebuiltPackage] = newList()
  val seen: Map[String, Bool] = newMap()
  var i = 0
  while i < work.count {
    visitStdlibPackage(work[i], byName, seen, result)
    i = i + 1
  }
  result
}

/// Adds `name` to `ordered` after the standard-library packages it imports.
func visitStdlibPackage(
  name: in String,
  byName: in Map[String, PrebuiltPackage],
  seen: in Map[String, Bool],
  ordered: in List[PrebuiltPackage],
) {
  if seen.containsKey(name) {
    return
  }
  seen[name] = true
  match mapGet(byName, name) {
    case Some(p) -> {
      for dep in p.buildRecord.imports {
        visitStdlibPackage(dep, byName, seen, ordered)
      }
      ordered.add(p)
    }
    case None -> ()
  }
}

/// The file name of the standard library's archive, and of its ThinLTO bitcode twin.
pub val nativeStdlibArchive: String = "libLyric.Stdlib.a"

pub val nativeStdlibLtoArchive: String = "libLyric.Stdlib.lto.a"

/// The standard-library packages that are .NET kernels, or built on one, and so cannot be lowered for native: a
/// native source build compiles them only when a program reaches them, which then fails with N0007.
func nativeUnusablePackage(pkg: in String): Bool {
  pkg == "Std.Format" or pkg == "Std.FormatHost" or pkg == "Std.Regex" or pkg == "Std.RegexSafe" or
    pkg == "Std.RegexHost" or
    pkg == "Std.UnicodeHost"
}

/// Compiles every package of the standard library `stdlibFiles` for `triple` ("" for the host) into
/// `<outDir>/<triple>/`: `libLyric.Stdlib.a` with one object per package, its bitcode twin, and per package a
/// `<Pkg>.lyri` and a `<Pkg>.native.toml`.
pub func buildNativeStdlibArchives(
  stdlibFiles: in List[NativeStdlibFile],
  outDir: in String,
  triple: in String,
  optLevel: in String,
): Bool {
  var effTriple = normalizeNativeTriple(triple)
  if effTriple.length == 0 {
    effTriple = normalizeNativeTriple(detectHostTriple())
  }
  if stdlibFiles.count == 0 {
    Console.error("error[B0070]: there are no standard library sources to build")
    return false
  }
  val order: List[String] = newList()
  val sources: Map[String, List[String]] = newMap()
  val paths: Map[String, List[String]] = newMap()
  for sf in stdlibFiles {
    val pkg = dottedPath(parse(sf.source).file.packageDecl.path)
    if not sources.containsKey(pkg) {
      order.add(pkg)
      val s: List[String] = newList()
      val p: List[String] = newList()
      sources.add(pkg, s)
      paths.add(pkg, p)
    }
    match (mapGet(sources, pkg), mapGet(paths, pkg)) {
      case (Some(s), Some(p)) -> {
        s.add(sf.source)
        p.add(sf.path)
      }
      case _ -> ()
    }
  }
  val packages: List[NativeSourcePackage] = newList()
  for pkg in order {
    if nativeUnusablePackage(pkg) {
      continue
    }
    match (mapGet(sources, pkg), mapGet(paths, pkg)) {
      case (Some(s), Some(p)) -> packages.add(NativeSourcePackage(name = pkg, sources = s, paths = p))
      case _ -> ()
    }
  }
  val dir = Path.join(outDir, nativeStdlibTriple(effTriple))
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[B0070]: cannot create " + dir + ": " + IOError.message(e))
      return false
    }
  }
  val noStdlib: List[NativeStdlibFile] = newList()
  val noStrings: List[String] = newList()
  val link = PrebuiltLink(library = "", elsewhere = newList(), archives = newList(), lto = false, stdlibDir = dir)
  compileNativeProject(
    packages,
    Path.join(dir, "Lyric.Stdlib"),
    noStdlib,
    effTriple,
    optLevel,
    noStrings,
    noStrings,
    noStrings,
    noStrings,
    "",
    true,
    "",
    Some(value = link)
  )
}

/// Splits the one module of the standard-library build into an object per package, archives them, and writes each
/// package's interface and build record.
func emitStdlibArchives(
  npkg: in NPackage,
  units: in List[CodegenUnit],
  link: in PrebuiltLink,
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  unlowerable: in Map[String, String],
): Bool {
  propagateUnavailable(npkg, unlowerable)
  val dir = link.stdlibDir
  val interner = newDefPathInterner()
  val ifaces: Map[String, Iface] = newMap()
  val ifaceBytes: Map[String, slice[Byte]] = newMap()
  for f in link.ifaces {
    match decodeIface(f.bytes, interner) {
      case Ok(i) -> {
        ifaces.add(f.pkg, i)
        ifaceBytes.add(f.pkg, f.bytes)
        for s in hiddenExportSymbols(f.pkg, i) {
          npkg.exported[s] = true
        }
      }
      case Err(why) -> {
        Console.error("error[I0010]: the interface of " + f.pkg + " cannot be read back: " + why)
        return false
      }
    }
  }
  exportCrossPackageReferences(npkg)
  val none: Map[String, Bool] = newMap()
  val objects: List[String] = newList()
  val ltoObjects: List[String] = newList()
  val parts: Map[String, NPackage] = newMap()
  for u in units {
    val pkg = u.pkgName
    if not ifaces.containsKey(pkg) {
      Console.error("error[I0010]: no interface was built for the standard-library package " + pkg)
      return false
    }
    val errors = genericInterfaceErrors(units, pkg)
    if errors.count > 0 {
      for e in errors {
        Console.error(e)
      }
      return false
    }
    val mine: Map[String, Bool] = newMap()
    mine[pkg] = true
    val part = partitionNativePackage(npkg, mine, none, false)
    parts.add(pkg, part)
    val llPath = Path.join(dir, pkg + ".ll")
    match File.writeText(llPath, lowerNativePackage(withRuntimeAbiReference(part))) {
      case Ok(_) -> ()
      case Err(e) -> {
        Console.error("error[N0002]: cannot write LLVM IR to " + llPath + ": " + IOError.message(e))
        return false
      }
    }
    val obj = Path.join(dir, pkg + ".o")
    val ltoObj = Path.join(dir, pkg + ".lto.o")
    if not compileNativeObject(llPath, obj, triple, optLevel, extraClangFlags, false) {
      return false
    }
    if not compileNativeObject(llPath, ltoObj, triple, optLevel, extraClangFlags, true) {
      return false
    }
    val _ = File.deleteFile(llPath)
    objects.add(obj)
    ltoObjects.add(ltoObj)
  }
  if not archiveObjects(Path.join(dir, nativeStdlibArchive), objects) {
    return false
  }
  if not archiveObjects(Path.join(dir, nativeStdlibLtoArchive), ltoObjects) {
    return false
  }
  for o in objects {
    val _ = File.deleteFile(o)
  }
  for o in ltoObjects {
    val _ = File.deleteFile(o)
  }
  val major = clangMajor()
  val archiveHashes: List[String] = newList()
  for name in [nativeStdlibArchive, nativeStdlibLtoArchive] {
    val path = Path.join(dir, name)
    match File.readBytes(path) {
      case Ok(b) -> archiveHashes.add(ifaceHash(b))
      case Err(e) -> {
        Console.error("error[N0027]: cannot read " + path + ": " + IOError.message(e))
        return false
      }
    }
  }
  for u in units {
    val pkg = u.pkgName
    val (i, bytes, part) = match (mapGet(ifaces, pkg), mapGet(ifaceBytes, pkg), mapGet(parts, pkg)) {
      case (Some(i), Some(b), Some(p)) -> (i, b, p)
      case _ -> return false
    }
    val tables: List[IfLinkTable] = newList()
    tables.add(nativeLinkTable(part, pkg, i))
    val linked = match IfaceBuild.withLinkageBytes(bytes, tables) {
      case Ok(l) -> l
      case Err(why) -> {
        Console.error("error[I0010]: the native linkage of " + pkg + " cannot be recorded: " + why)
        return false
      }
    }
    val files: List[NativeInterfaceFile] = newList()
    files.add(NativeInterfaceFile(pkg = pkg, bytes = linked))
    if not writeNativeInterfaces(files, Path.join(dir, pkg)) {
      return false
    }
    val buildRecord = NativeBuildRecord(
      pkg = pkg,
      sourceOnly = hasUncarriableGeneric(i),
      rtAbi = runtimeAbiVersion,
      nativeAbi = nativeAbiVersion,
      interfaceHash = ifaceHash(linked),
      archiveHash = archiveHashes[0],
      ltoArchiveHash = archiveHashes[1],
      llvmMajor = major,
      compiler = Ver.VERSION() + " " + Ver.BUILD_ID(),
      imports = match mapGet(link.stdImports, pkg) { case Some(l) -> l; case None -> u.imports },
      stdPackages = newList(),
      stdSymbols = newList(),
      linkLibs = u.nativeLibs,
      unavailable = unavailableOf(npkg, unlowerable, pkg),
      dtors = unitDtors(u),
      depends = newList()
    )
    val tomlPath = Path.join(dir, pkg + ".native.toml")
    match File.writeText(tomlPath, renderNativeRecord(buildRecord)) {
      case Ok(_) -> ()
      case Err(e) -> {
        Console.error("error[N0027]: cannot write " + tomlPath + ": " + IOError.message(e))
        return false
      }
    }
  }
  true
}

/// Whether `i` declares a generic whose contracts it could not record whole, which a consumer cannot specialise.
func hasUncarriableGeneric(i: in Iface): Bool {
  for d in i.decls {
    match d.detail {
      case IfDFunc(tps, _, _, _, _, _, _) -> if tps.count > 0 {
        match d.contracts {
          case Some(c) -> if not (c.complete and c.postComplete) { return true }
          case None -> ()
        }
      }
      case _ -> ()
    }
  }
  false
}

/// Marks as exported every function and global that a function of another package refers to, such as the instance of a
/// generic one package declares and another specialises: its own package's object is the one that defines it.
func exportCrossPackageReferences(npkg: in NPackage) {
  for f in npkg.functions {
    match mapGet(npkg.owners, f.name) {
      case Some(owner) -> {
        for r in symbolsReferencedBy(f) {
          match mapGet(npkg.owners, r) {
            case Some(other) -> if other != owner { npkg.exported[r] = true }
            case None -> ()
          }
        }
      }
      case None -> ()
    }
  }
}

/// Adds to `unavailable` every function that refers to one already in it, with that one's reason: calling it would
/// reach the stub, as a source build's reachability walk would reach the function it cannot lower.
func propagateUnavailable(npkg: in NPackage, unavailable: in Map[String, String]) {
  if unavailable.count == 0 {
    return
  }
  val refs: List[List[String]] = newList()
  for f in npkg.functions {
    refs.add(symbolsReferencedBy(f))
  }
  var changed = true
  while changed {
    changed = false
    var i = 0
    while i < npkg.functions.count {
      val name = npkg.functions[i].name
      if not unavailable.containsKey(name) {
        for r in refs[i] {
          match mapGet(unavailable, r) {
            case Some(why) -> {
              unavailable[name] = why
              changed = true
              break
            }
            case None -> ()
          }
        }
      }
      i = i + 1
    }
  }
}

/// The `symbol|reason` entries of `unavailable` that belong to `pkg`.
func unavailableOf(npkg: in NPackage, unavailable: in Map[String, String], pkg: in String): List[String] {
  val entries: List[String] = newList()
  for f in npkg.functions {
    match mapGet(unavailable, f.name) {
      case Some(why) -> if mapGet(npkg.owners, f.name) == Some(value = pkg) { entries.add(f.name + "|" + why) }
      case None -> ()
    }
  }
  entries
}

func archiveObjects(archive: in String, objects: in List[String]): Bool {
  val _ = File.deleteFile(archive)
  val found = llvmAr()
  // Xcode has no llvm-ar; its `libtool` indexes Apple clang's objects and bitcode, and `-D` keeps it deterministic.
  val appleTool = found == "llvm-ar" and nativeTargetOs("") == "macos"
  val args: List[String] = newList()
  if appleTool {
    args.add("-static")
    args.add("-D")
    args.add("-o")
  } else {
    args.add("rcsD")
  }
  args.add(archive)
  for o in objects {
    args.add(o)
  }
  runArchiveTool(if appleTool { "libtool" } else { found }, args, archive)
}

// ── Prebuilt dependency archives (docs/76 N-P0) ──────────────────────────────
/// The internal switch that builds every path dependency of a project to its own static archive and links the
/// program against those archives: `objects`, or `lto` for ThinLTO bitcode.  The consumer still reads the source;
/// consuming the interface instead is N-P1.
val prebuiltSwitch: String = "LYRIC_NATIVE_PREBUILT"

/// With the switch above, `1` builds every object with AddressSanitizer instrumentation.
val prebuiltSanitizeSwitch: String = "LYRIC_NATIVE_PREBUILT_ASAN"

/// One compile of a separately built project: either the archive of `library`, or (`library` empty) the program
/// that links `archives`, whose packages are `elsewhere`.
record PrebuiltLink {
  library: String
  elsewhere: List[String]
  archives: List[String]
  lto: Bool
  ifaces: List[NativeInterfaceFile] = newList()
  /// The prebuilt packages the program links, in dependency order.
  loaded: List[PrebuiltPackage] = newList()
  /// The bundled standard-library packages of the build.
  stdUnits: List[String] = newList()
  /// For a library: the dependencies of this project already built to their own archives beside this one.
  builtDeps: List[String] = newList()
  /// For a library: its version, and the version of each dependency compiled from source beside it.
  version: String = ""
  builtVersions: Map[String, String] = newMap()
  /// For a library: the packages its source imports.
  imports: List[String] = newList()
  /// For a library set (docs/76 §2): every archive is written twice, as objects and as ThinLTO bitcode.
  withBitcode: Bool = false
  /// Non-empty for the standard-library build: the directory the archives, interfaces and records go to.
  stdlibDir: String = ""
  /// For the standard-library build: every package each package imports, aliased imports included.
  stdImports: Map[String, List[String]] = newMap()
}

/// The `libraryRoot` that means every package of the build is a library (the standard-library build).
val everyPackage: String = "*"

/// The packages `root` and every package of `packages` it imports, transitively.
func importClosureOf(root: in String, imports: in Map[String, List[String]]): Map[String, Bool] {
  val seen: Map[String, Bool] = newMap()
  val work: List[String] = newList()
  work.add(root)
  seen[root] = true
  var i = 0
  while i < work.count {
    val cur = work[i]
    i = i + 1
    match mapGet(imports, cur) {
      case Some(deps) -> {
        for d in deps {
          if imports.containsKey(d) and not seen.containsKey(d) {
            seen[d] = true
            work.add(d)
          }
        }
      }
      case None -> ()
    }
  }
  seen
}

func compileWithPrebuiltDependencies(
  packages: in List[NativeSourcePackage],
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool,
  mode: in String,
): Bool {
  if mode != "objects" and mode != "lto" {
    Console.error("error[N0027]: " + prebuiltSwitch + " is 'objects' or 'lto', not '" + mode + "'")
    return false
  }
  val fe = match nativeProjectFrontEnd(packages, stdlibFiles, triple, defines, activeFeatures, declaredFeatures, packageVersion, "", printDiagnostics()) {
    case Some(f) -> f
    case None -> return false
  }
  val order = match pipeDependencyOrder(printDiagnostics(), fe.ownFiles) {
    case Some(o) -> o
    case None -> return false
  }
  val names: List[String] = newList()
  val imports: Map[String, List[String]] = newMap()
  for f in fe.ownFiles {
    val name = dottedPath(f.packageDecl.path)
    names.add(name)
    val deps: List[String] = newList()
    for im in f.imports {
      deps.add(dottedPath(im.path))
    }
    imports[name] = deps
  }
  val archiveDir = outputPath + ".prebuilt"
  match File.createDir(archiveDir) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0027]: cannot create " + archiveDir + ": " + IOError.message(e))
      return false
    }
  }
  val libraries: List[String] = newList()
  val archives: List[String] = newList()
  for oi in order {
    if oi < packages.count and isDependencyPackage(packages[oi]) {
      val lib = names[oi]
      val closure = importClosureOf(lib, imports)
      val subset: List[NativeSourcePackage] = newList()
      var pi = 0
      while pi < packages.count {
        if closure.containsKey(names[pi]) {
          subset.add(packages[pi])
        }
        pi = pi + 1
      }
      val archive = Path.join(archiveDir, "lib" + lib + ".a")
      val builtDeps: List[String] = newList()
      for d in libraries {
        if closure.containsKey(d) {
          builtDeps.add(d)
        }
      }
      val imported: List[String] = newList()
      for n in imports[lib] {
        imported.add(n)
      }
      val link = PrebuiltLink(
        imports = imported,
        library = lib,
        elsewhere = newList(),
        archives = newList(),
        lto = mode == "lto",
        builtDeps = builtDeps,
        version = packageVersion,
        builtVersions = dependencyVersions(subset)
      )
      if not compileNativeProject(subset, archive, stdlibFiles, triple, optLevel, extraClangFlags, defines, activeFeatures, declaredFeatures, packageVersion, contractsEnabled, "", Some(value = link)) {
        return false
      }
      libraries.add(lib)
      archives.add(archive)
    }
  }
  // A library goes on the link line before what it imports.
  val linkOrder: List[String] = newList()
  var ai = archives.count - 1
  while ai >= 0 {
    linkOrder.add(archives[ai])
    ai = ai - 1
  }
  val program = PrebuiltLink(library = "", elsewhere = libraries, archives = linkOrder, lto = mode == "lto")
  compileNativeProject(
    packages,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    activeFeatures,
    declaredFeatures,
    packageVersion,
    contractsEnabled,
    "",
    if libraries.count > 0 { Some(value = program) } else { None }
  )
}

/// An interface whose methods have type parameters of their own cannot be consumed prebuilt (docs/76 §3 item 6):
/// its vtable layout depends on every instantiation in the program.
func genericInterfaceErrors(units: in List[CodegenUnit], library: in String): List[String] {
  val errors: List[String] = newList()
  for u in units {
    if u.pkgName == library {
      for i in u.interfaces {
        for m in i.members {
          val isGenericMethod = match m {
            case IMSig(sig) -> isSome(sig.generics)
            case IMFunc(fn) -> isSome(fn.generics)
            case IMAssoc(_) -> false
          }
          if isGenericMethod {
            errors.add(
              "error[B0066]: the interface '" + library + "." + i.name +
                "' has a method with type parameters of its own, which a prebuilt library cannot export " +
                "(docs/76 section 3); build this dependency from source"
            )
            break
          }
        }
      }
    }
  }
  errors
}

/// The symbols of the hidden exports the interface `bytes` of `library` names, so its private functions that
/// consumers specialise against are visible to them.
func hiddenExportSymbols(library: in String, i: in Iface): List[String] {
  val symbols: List[String] = newList()
  for d in i.decls {
    if ifKindCode(d.kind) == ifKindCode(IfKFunc) and ifVisCode(d.vis) == ifVisCode(IfHidden) and d.path.segments.count == 1 {
      match d.detail {
        case IfDFunc(tps, params, _, _, _, _, _) -> if tps.count == 0 {
          val seg = d.path.segments[0]
          val name = match Str.indexOf(seg, "(") { case Some(p) -> Str.substring(seg, 0, p); case None -> seg }
          symbols.add(library + "." + name + "." + params.count.toString())
        }
        case _ -> ()
      }
    }
  }
  symbols
}

/// The native linkage table of `library` (docs/70 §9.5): the symbol of every export, keyed by the declaration's
/// DefPath where the interface declares it as a top-level function, else `Pkg::<symbol without the package>`.
func nativeLinkTable(npkg: in NPackage, library: in String, i: in Iface): IfLinkTable {
  val entries: List[IfLink] = newList()
  val recorded: Map[String, Bool] = newMap()
  for d in i.decls {
    if ifKindCode(d.kind) == ifKindCode(IfKFunc) and d.path.segments.count == 1 {
      match d.detail {
        case IfDFunc(tps, params, _, _, _, _, _) -> if tps.count == 0 {
          val seg = d.path.segments[0]
          val name = match Str.indexOf(seg, "(") { case Some(p) -> Str.substring(seg, 0, p); case None -> seg }
          val symbol = library + "." + name + "." + params.count.toString()
          if npkg.exported.containsKey(symbol) {
            recorded[symbol] = true
            entries.add(
              IfLink(
                key = defPathKey(d.path),
                kind = IfLkFunc,
                owner = "",
                name = symbol,
                shape = nativeLinkShape,
                flags = if ifVisCode(d.vis) == ifVisCode(IfHidden) { ifLinkHidden } else { 0 }
              )
            )
          }
        }
        case _ -> ()
      }
    }
  }
  for f in npkg.functions {
    if not recorded.containsKey(f.name) and mapGet(npkg.owners, f.name) == Some(value = library) and npkg.exported.containsKey(f.name) {
      recorded[f.name] = true
      entries.add(
        IfLink(key = nativeLinkKey(library, f.name), kind = IfLkFunc, owner = "", name = f.name, shape = nativeLinkShape)
      )
    }
  }
  IfLinkTable(target = "native", entries = entries)
}

/// The key of a symbol of `library` that no top-level function of the interface declares: `Pkg::name/arity`,
/// where the symbol is `Pkg.name.arity`, or `mvensure.Pkg.name` for a module value's accessor and `Pkg.name` for
/// the package initialiser.
func nativeLinkKey(library: in String, symbol: in String): String {
  val accessor = "mvensure."
  val isAccessor = Str.startsWith(symbol, accessor)
  val qualified = if isAccessor { Str.substring(symbol, accessor.length) } else { symbol }
  var name = Str.substring(qualified, library.length + 1)
  var arity = 0
  match Str.lastIndexOf(name, ".") {
    case Some(dot) -> match Parse.parseOptInt(Str.substring(name, dot + 1)) {
      case Some(n) -> {
        arity = n
        name = Str.substring(name, 0, dot)
      }
      case None -> ()
    }
    case None -> ()
  }
  library + "::" + (if isAccessor { accessor } else { "" }) + name + "/" + arity.toString()
}

/// The ABI tag of a native linkage entry: the C convention of the current code generator.
val nativeLinkShape: String = "c1"

/// Builds `library`'s archive at `outputPath` from `npkg` and writes its interface beside it, with the native
/// linkage table recorded.
func emitNativeArchive(
  npkg0: in NPackage,
  units: in List[CodegenUnit],
  link: in PrebuiltLink,
  outputPath: in String,
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
): Bool {
  val library = link.library
  val errors = genericInterfaceErrors(units, library)
  if errors.count > 0 {
    for e in errors {
      Console.error(e)
    }
    return false
  }
  val interner = newDefPathInterner()
  var iface: Option[Iface] = None
  var bytes: Option[slice[Byte]] = None
  for f in link.ifaces {
    if f.pkg == library {
      match decodeIface(f.bytes, interner) {
        case Ok(i) -> {
          iface = Some(value = i)
          bytes = Some(value = f.bytes)
        }
        case Err(why) -> {
          Console.error("error[I0010]: the interface of " + library + " cannot be read back: " + why)
          return false
        }
      }
    }
  }
  val mine: Map[String, Bool] = newMap()
  mine[library] = true
  val none: Map[String, Bool] = newMap()
  match iface {
    case Some(i) -> {
      for s in hiddenExportSymbols(library, i) {
        npkg0.exported[s] = true
      }
    }
    case None -> ()
  }
  val part = partitionNativePackage(npkg0, mine, none, false)
  val instrumented = if wantsAsan(extraClangFlags) { withAddressSanitizer(part) } else { part }
  val ll = lowerNativePackage(withRuntimeAbiReference(instrumented))
  val llPath = outputPath + ".ll"
  val objPath = outputPath + ".o"
  match File.writeText(llPath, ll) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0002]: cannot write LLVM IR to " + llPath + ": " + IOError.message(e))
      return false
    }
  }
  if not compileNativeObject(llPath, objPath, triple, optLevel, extraClangFlags, link.lto) {
    return false
  }
  val objects: List[String] = newList()
  objects.add(objPath)
  if not archiveObjects(outputPath, objects) {
    return false
  }
  var bitcodePath = ""
  if link.withBitcode {
    bitcodePath = ltoArchivePath(outputPath)
    val ltoObj = outputPath + ".lto.o"
    if not compileNativeObject(llPath, ltoObj, triple, optLevel, extraClangFlags, true) {
      return false
    }
    val ltoObjects: List[String] = newList()
    ltoObjects.add(ltoObj)
    if not archiveObjects(bitcodePath, ltoObjects) {
      return false
    }
    val _ = File.deleteFile(ltoObj)
  }
  val _ = File.deleteFile(objPath)
  if Environment.getVarOrDefault("LYRIC_KEEP_LL", "").length == 0 {
    val _ = File.deleteFile(llPath)
  }
  match (iface, bytes) {
    case (Some(i), Some(b)) -> {
      val tables: List[IfLinkTable] = newList()
      tables.add(nativeLinkTable(part, library, i))
      match IfaceBuild.withLinkageBytes(b, tables) {
        case Ok(linked) -> {
          val linkedFiles: List[NativeInterfaceFile] = newList()
          linkedFiles.add(NativeInterfaceFile(pkg = library, bytes = linked))
          if not writeBuildRecord(part, npkg0, units, link, outputPath, linked, bitcodePath) {
            return false
          }
          writeNativeInterfaces(linkedFiles, outputPath)
        }
        case Err(why) -> {
          Console.error("error[I0010]: the native linkage of " + library + " cannot be recorded: " + why)
          false
        }
      }
    }
    case _ -> {
      Console.error("error[I0010]: no interface was built for the library " + library)
      false
    }
  }
}

/// Compiles the IR at `llPath` to a relocatable object for a library archive.
func compileNativeObject(
  llPath: in String,
  objPath: in String,
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  lto: in Bool,
): Bool {
  val args: List[String] = newList()
  args.add("-c")
  args.add("-O" + (if optLevel.length > 0 { optLevel } else { "2" }))
  for f in extraClangFlags {
    // Link inputs and libraries belong to the program link.
    if not (Str.startsWith(f, "-l") or Str.startsWith(f, "-L") or Str.startsWith(f, "-Wl,")) {
      args.add(f)
    }
  }
  // Windows code is position-independent already, and clang rejects the flag there.
  if not isWindowsTriple(triple) {
    args.add("-fPIC")
  }
  args.add("-ffunction-sections")
  args.add("-fdata-sections")
  if lto {
    args.add("-flto=thin")
  }
  if triple.length > 0 {
    args.add("--target=" + triple)
  }
  args.add(llPath)
  args.add("-o")
  args.add(objPath)
  runArchiveTool(objectClang, args, llPath)
}

/// `<Pkg>.native.toml` beside the archive at `outputPath` (docs/76 §2): what a consumer checks and roots.
func writeBuildRecord(
  part: in NPackage,
  whole: in NPackage,
  units: in List[CodegenUnit],
  link: in PrebuiltLink,
  outputPath: in String,
  ifaceBytes: in slice[Byte],
  bitcodePath: in String = "",
): Bool {
  val library = link.library
  val dir = Path.dirname(outputPath)
  val stdUnits: Map[String, Bool] = newMap()
  for p in link.stdUnits {
    stdUnits[p] = true
  }
  // The standard-library symbols the archive declares and does not define.
  val stdSymbols: List[String] = newList()
  for e in part.externDecls {
    match mapGet(whole.owners, e.name) {
      case Some(owner) -> if stdUnits.containsKey(owner) { stdSymbols.add(e.name) }
      case None -> ()
    }
  }
  for g in part.globals {
    if g.linkage == "external hidden global" {
      match mapGet(whole.owners, g.name) {
        case Some(owner) -> if stdUnits.containsKey(owner) { stdSymbols.add(g.name) }
        case None -> ()
      }
    }
  }
  val libs: List[String] = newList()
  val dtors: List[NativeDtorEntry] = newList()
  for u in units {
    for lib in u.nativeLibs {
      if not stringInList(libs, lib) {
        libs.add(lib)
      }
    }
    if u.pkgName == library {
      for d in unitDtors(u) {
        dtors.add(d)
      }
    }
  }
  val deps: Map[String, NativeDepIface] = newMap()
  for name in link.builtDeps {
    val path = Path.join(dir, name + ".lyri")
    val bytes = match File.readBytes(path) {
      case Ok(b) -> b
      case Err(e) -> {
        Console.error("error[I0010]: cannot read " + path + ": " + IOError.message(e))
        return false
      }
    }
    match nativeDepIface(bytes) {
      case Ok(dep) -> {
        val version = match mapGet(link.builtVersions, name) { case Some(v) -> v; case None -> "" }
        deps.add(name, dep.copy(version = version))
      }
      case Err(why) -> {
        Console.error("error[I0010]: the interface " + path + " cannot be read: " + why)
        return false
      }
    }
  }
  for p in link.loaded {
    deps[p.name] = p.dep
  }
  // What the library's code names of its dependencies (docs/76 §4.3).
  val referenced: List[String] = newList()
  for u in units {
    if u.pkgName == library {
      for t in u.tir {
        for entry in t.pkg.symbols {
          match mapGet(t.names, entry.sym.id) {
            case Some(key) -> if deps.containsKey(declPackage(key)) { referenced.add(key) }
            case None -> ()
          }
        }
      }
    }
  }
  val archiveHash = match File.readBytes(outputPath) {
    case Ok(b) -> ifaceHash(b)
    case Err(e) -> {
      Console.error("error[N0027]: cannot read " + outputPath + ": " + IOError.message(e))
      return false
    }
  }
  val wasmImports: List[NativeWasmImport] = newList()
  val importErrors: List[String] = newList()
  for u in units {
    if u.pkgName == library {
      val declared: List[WasmImport] = newList()
      collectUnitImports(u, declared, importErrors)
      for i in declared {
        wasmImports.add(
          NativeWasmImport(name = i.name, ret = i.ret, paramNames = i.paramNames, params = i.params, module = i.module)
        )
      }
    }
  }
  if importErrors.count > 0 {
    for e in importErrors {
      Console.error(e)
    }
    return false
  }
  var bitcodeHash = ""
  if bitcodePath.length > 0 {
    bitcodeHash = match File.readBytes(bitcodePath) {
      case Ok(b) -> ifaceHash(b)
      case Err(e) -> {
        Console.error("error[N0027]: cannot read " + bitcodePath + ": " + IOError.message(e))
        return false
      }
    }
  }
  val buildRecord = NativeBuildRecord(
    pkg = library,
    version = link.version,
    rtAbi = runtimeAbiVersion,
    nativeAbi = nativeAbiVersion,
    interfaceHash = ifaceHash(ifaceBytes),
    archiveHash = archiveHash,
    ltoArchiveHash = bitcodeHash,
    llvmMajor = if link.lto or bitcodePath.length > 0 { clangMajor() } else { 0 },
    compiler = Ver.VERSION() + " " + Ver.BUILD_ID(),
    imports = link.imports,
    stdPackages = link.stdUnits,
    stdSymbols = stdSymbols,
    linkLibs = libs,
    wasmImports = wasmImports,
    dtors = dtors,
    depends = referencedDependencies(referenced, deps)
  )
  val tomlPath = Path.join(dir, library + ".native.toml")
  match File.writeText(tomlPath, renderNativeRecord(buildRecord)) {
    case Ok(_) -> true
    case Err(e) -> {
      Console.error("error[N0027]: cannot write " + tomlPath + ": " + IOError.message(e))
      false
    }
  }
}

func unitDtors(u: in CodegenUnit): List[NativeDtorEntry] {
  val dtors: List[NativeDtorEntry] = newList()
  for t in mapKeys(u.nativeDtors) {
    match mapGet(u.nativeDtors, t) {
      case Some(sym) -> dtors.add(NativeDtorEntry(typeName = t, symbol = sym))
      case None -> ()
    }
  }
  dtors
}

func stringInList(xs: in List[String], x: in String): Bool {
  for y in xs {
    if y == x {
      return true
    }
  }
  false
}

/// The clang that compiles a library's objects and ThinLTO bitcode, on every triple: wasm32 included, where wasi-sdk's
/// clang only links the program.
val objectClang: String = "clang"

/// The upstream LLVM major of `objectClang` (D1586), 0 when it does not say.  It is the LLVM a build record names as `llvm_major`,
/// having written the bitcode.
func clangMajor(): Int {
  clangMajorOf(objectClang)
}

/// The major version of the LLVM that reads bitcode when linking for `triple` under `--lto`: wasi-sdk's clang (whose
/// `wasm-ld` links) for wasm32, else the host's.
func linkerClangMajor(triple: in String): Int {
  if isWasmTriple(normalizeNativeTriple(triple)) {
    val wasiSdk = findWasiSdk()
    if wasiSdk.length > 0 {
      return clangMajorOf(Path.join(Path.join(wasiSdk, "bin"), "clang"))
    }
  }
  clangMajor()
}

func clangMajorOf(clang: in String): Int {
  val args: List[String] = newList()
  args.add("--version")
  match Process.runCapture(clang, args, 60000) {
    case Ok(res) -> llvmMajorOfClangVersion(res.stdout)
    case Err(_) -> 0
  }
}

// ── A library's archive set (docs/76 §2) ────────────────────────────────────
/// The internal switch that builds the project's own packages, none of them linked into a program, into the
/// directory it names: per package `lib<Pkg>.a`, `lib<Pkg>.lto.a`, `<Pkg>.lyri` and `<Pkg>.native.toml`.
val libraryDirSwitch: String = "LYRIC_NATIVE_LIBRARY_DIR"

/// The ThinLTO twin of the archive at `archive` (`lib<Pkg>.lto.a`).
func ltoArchivePath(archive: in String): String {
  if Str.endsWith(archive, ".a") {
    Str.substring(archive, 0, archive.length - 2) + ".lto.a"
  } else {
    archive + ".lto.a"
  }
}

func compileLibraryArchives(
  dir: in String,
  packages: in List[NativeSourcePackage],
  prebuilt: in List[PrebuiltPackage],
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool,
): Bool {
  val prebuiltNames: List[String] = newList()
  for p in dependencyOrderOfPrebuilt(prebuilt) {
    prebuiltNames.add(p.name)
  }
  val fe = match nativeProjectFrontEnd(packages, stdlibFiles, triple, defines, activeFeatures, declaredFeatures, packageVersion, "", printDiagnostics(), prebuilt) {
    case Some(f) -> f
    case None -> return false
  }
  val order = match pipeDependencyOrder(printDiagnostics(), fe.ownFiles) {
    case Some(o) -> o
    case None -> return false
  }
  val names: List[String] = newList()
  val imports: Map[String, List[String]] = newMap()
  for f in fe.ownFiles {
    val name = dottedPath(f.packageDecl.path)
    names.add(name)
    val deps: List[String] = newList()
    for im in f.imports {
      deps.add(dottedPath(im.path))
    }
    imports[name] = deps
  }
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> {
      Console.error("error[N0027]: cannot create " + dir + ": " + IOError.message(e))
      return false
    }
  }
  // A dependency is compiled beside the library's packages, as their records hash what they use of it, and its
  // files are removed afterwards: a consumer supplies it itself.
  val built: List[String] = newList()
  val dependencyFiles: List[String] = newList()
  for oi in order {
    if oi >= packages.count {
      continue
    }
    val lib = names[oi]
    val closure = importClosureOf(lib, imports)
    val subset: List[NativeSourcePackage] = newList()
    var pi = 0
    while pi < packages.count {
      if closure.containsKey(names[pi]) {
        subset.add(packages[pi])
      }
      pi = pi + 1
    }
    val builtDeps: List[String] = newList()
    for d in built {
      if closure.containsKey(d) {
        builtDeps.add(d)
      }
    }
    val imported: List[String] = newList()
    for n in imports[lib] {
      imported.add(n)
    }
    val archive = Path.join(dir, "lib" + lib + ".a")
    val link = PrebuiltLink(
      imports = imported,
      library = lib,
      elsewhere = prebuiltNames,
      archives = newList(),
      lto = false,
      loaded = dependencyOrderOfPrebuilt(prebuilt),
      builtDeps = builtDeps,
      version = packageVersion,
      builtVersions = dependencyVersions(subset),
      withBitcode = not isDependencyPackage(packages[oi])
    )
    if not compileNativeProject(subset, archive, stdlibFiles, triple, optLevel, extraClangFlags, defines, activeFeatures, declaredFeatures, packageVersion, contractsEnabled, "", Some(value = link)) {
      return false
    }
    built.add(lib)
    if isDependencyPackage(packages[oi]) {
      dependencyFiles.add(archive)
      dependencyFiles.add(Path.join(dir, lib + ".lyri"))
      dependencyFiles.add(Path.join(dir, lib + ".native.toml"))
    }
  }
  for f in dependencyFiles {
    val _ = File.deleteFile(f)
  }
  true
}

// ── Consuming prebuilt dependencies (docs/76 N-P1) ──────────────────────────
/// The directory holding the prebuilt libraries (`<Pkg>.native.toml`, `<Pkg>.lyri`, `lib<Pkg>.a`) that stand in for
/// dependency packages with no sources.  The CLI hands those packages to the bridge with no sources.
val prebuiltDirSwitch: String = "LYRIC_NATIVE_PREBUILT_DIR"

// The first of the directories `dirs` (one per line) holding the build record of `name`; the first one when none does.
func prebuiltDirOf(dirs: in String, name: in String): String {
  val list = Str.split(dirs, "\n")
  for d in list {
    if File.fileExists(Path.join(d, name + ".native.toml")) {
      return d
    }
  }
  list[0]
}

// Why the bitcode of the prebuilt library `p` cannot be linked, or `None`: it needs a `.lto.a` that is the one its
// record was written with (a set with bitcode only is its own archive), in a version the linker for `triple` reads.
func ltoArchiveProblem(p: in PrebuiltPackage, triple: in String): Option[String] {
  val expected = p.buildRecord.ltoArchiveHash
  if expected.length == 0 and p.buildRecord.llvmMajor == 0 {
    return Some(value = "error[B0078]: '" + p.name + "' was published without bitcode; build without --lto")
  }
  if expected.length > 0 {
    val path = ltoArchivePath(p.archive)
    val bytes = match File.readBytes(path) {
      case Ok(b) -> b
      case Err(_) -> return Some(value = "error[B0078]: '" + p.name + "' has no bitcode archive " + path)
    }
    if ifaceHash(bytes) != expected {
      return Some(
        value = "error[B0078]: " + path + " is not the archive the build record of '" + p.name + "' was written with"
      )
    }
  }
  ltoVersionProblem(p.name, p.buildRecord.llvmMajor, linkerClangMajor(triple))
}

// The packages of a build split into those with sources and those taken prebuilt from `dirs`.
record PrebuiltDependencies {
  sourced: List[NativeSourcePackage]
  loaded: List[PrebuiltPackage]
}

// Loads the prebuilt packages and checks them: the ABI (docs/76 §4.2) and, against each other, what they were compiled
// against (§4.3).  Both checks come before anything is compiled or linked.
func loadPrebuiltDependencies(dirs: in String, packages: in List[NativeSourcePackage]): Option[PrebuiltDependencies] {
  val sourced: List[NativeSourcePackage] = newList()
  val loaded: List[PrebuiltPackage] = newList()
  var errors = 0
  for pkg in packages {
    if pkg.sources.count > 0 {
      sourced.add(pkg)
      continue
    }
    match loadPrebuiltPackage(prebuiltDirOf(dirs, pkg.name), pkg.name) {
      case Ok(p) -> loaded.add(p)
      case Err(why) -> {
        Console.error(why)
        errors = errors + 1
      }
    }
  }
  val byName: Map[String, NativeDepIface] = newMap()
  for p in loaded {
    byName.add(p.name, p.dep)
  }
  val fromSource: Map[String, Bool] = newMap()
  for p in sourced {
    fromSource[p.name] = true
  }
  for p in loaded {
    val found = abiMismatchErrors(p.buildRecord, runtimeAbiVersion, nativeAbiVersion)
    for e in found {
      Console.error(e)
      errors = errors + 1
    }
    if found.count == 0 {
      for e in dependencyDriftErrors(p.buildRecord, byName, fromSource) {
        Console.error(e)
        errors = errors + 1
      }
    }
  }
  if errors > 0 {
    return None
  }
  Some(value = PrebuiltDependencies(sourced = sourced, loaded = loaded))
}

val ltoShapeError: String = "error[N0027]: --lto builds executables only; a --shape build does not take it"

// The internal switch `lyric build --lto` and `[native] lto = true` set (docs/76 §2.2).
val ltoSwitch: String = "LYRIC_NATIVE_LTO"

func ltoRequested(): Bool {
  Environment.getVarOrDefault(ltoSwitch, "") == "1"
}

/// The build of `packages`, those with no sources linked from the archives in `dir` and read from their interfaces.
func compileAgainstPrebuilt(
  dir: in String,
  packages: in List[NativeSourcePackage],
  outputPath: in String,
  stdlibFiles: in List[NativeStdlibFile],
  triple: in String,
  optLevel: in String,
  extraClangFlags: in List[String],
  defines: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  packageVersion: in String,
  contractsEnabled: in Bool,
  wantLto: in Bool,
  shape: in String = "",
): Bool {
  val deps = match loadPrebuiltDependencies(dir, packages) { case Some(d) -> d; case None -> return false }
  val sourced = deps.sourced
  val loaded = deps.loaded
  val ordered = dependencyOrderOfPrebuilt(loaded)
  // A library goes on the link line before what it was compiled against.
  val archives: List[String] = newList()
  val names: List[String] = newList()
  var lto = false
  for p in ordered {
    names.add(p.name)
    // A set with a separate `.lto.a` links its objects here; a bitcode-only set must be linked with LTO.
    if p.buildRecord.llvmMajor > 0 and p.buildRecord.ltoArchiveHash.length == 0 {
      lto = true
    }
  }
  if wantLto {
    // Every library links its bitcode, which this clang must be able to read (docs/76 §2.2).
    lto = true
    for p in ordered {
      match ltoArchiveProblem(p, triple) {
        case Some(why) -> {
          Console.error(why)
          return false
        }
        case None -> ()
      }
    }
  }
  var ai = ordered.count - 1
  while ai >= 0 {
    val p = ordered[ai]
    archives.add(if wantLto and p.buildRecord.ltoArchiveHash.length > 0 { ltoArchivePath(p.archive) } else { p.archive })
    ai = ai - 1
  }
  if ordered.count == 0 {
    return compileNativeProject(
      sourced,
      outputPath,
      stdlibFiles,
      triple,
      optLevel,
      extraClangFlags,
      defines,
      activeFeatures,
      declaredFeatures,
      packageVersion,
      contractsEnabled,
      shape,
      if lto {
        Some(value = PrebuiltLink(library = "", elsewhere = newList(), archives = newList(), lto = true))
      } else {
        None
      }
    )
  }
  val link = PrebuiltLink(library = "", elsewhere = names, archives = archives, lto = lto, loaded = ordered)
  compileNativeProject(
    sourced,
    outputPath,
    stdlibFiles,
    triple,
    optLevel,
    extraClangFlags,
    defines,
    activeFeatures,
    declaredFeatures,
    packageVersion,
    contractsEnabled,
    shape,
    Some(value = link)
  )
}

/// The version of each dependency package of `packages`, by name.
func dependencyVersions(packages: in List[NativeSourcePackage]): Map[String, String] {
  val versions: Map[String, String] = newMap()
  for source in packages {
    match source.features {
      case Some(f) -> versions[source.name] = f.version
      case None -> ()
    }
  }
  versions
}

/// The packages the libraries in `prebuilt` were compiled against that are not prebuilt themselves.
func dependenciesOfPrebuilt(prebuilt: in List[PrebuiltPackage]): Map[String, Bool] {
  val held: Map[String, Bool] = newMap()
  for p in prebuilt {
    held[p.name] = true
  }
  val deps: Map[String, Bool] = newMap()
  for p in prebuilt {
    for d in p.buildRecord.depends {
      if not held.containsKey(d.pkg) {
        deps[d.pkg] = true
      }
    }
  }
  deps
}

/// Reports `B0068` for what the libraries in `libraries` rely on of `pkg` that the source built here, whose interface
/// is `bytes`, lacks or has changed.
func checkSourceDependency(libraries: in List[PrebuiltPackage], pkg: in String, bytes: in slice[Byte]): Bool {
  val dep = match nativeDepIface(bytes) {
    case Ok(d) -> d
    case Err(why) -> {
      Console.error("error[I0010]: the interface of " + pkg + " cannot be read back: " + why)
      return false
    }
  }
  var errors = 0
  for p in libraries {
    for e in sourceDriftErrors(p.buildRecord, pkg, dep) {
      Console.error(e)
      errors = errors + 1
    }
  }
  errors == 0
}

/// The names of the prebuilt packages `used` and of `files`, each after the packages among them it imports, in the
/// order the imports are written (D1726).  A prebuilt library may import a package built from source here.  With a
/// program's `entry` package, only the packages it reaches; with "", every one.
func initOrderOfPackages(used: in List[PrebuiltPackage], files: in List[SourceFile], entry: in String): List[String] {
  val names: List[String] = newList()
  val imports: Map[String, List[String]] = newMap()
  for p in used {
    names.add(p.name)
    imports[p.name] = p.buildRecord.imports
  }
  for f in files {
    val name = dottedPath(f.packageDecl.path)
    names.add(name)
    // A copy, so a prebuilt package's recorded imports are not appended to.
    val deps: List[String] = newList()
    match mapGet(imports, name) {
      case Some(recorded) -> {
        for d in recorded {
          deps.add(d)
        }
      }
      case None -> ()
    }
    imports[name] = deps
    for im in f.imports {
      if not im.isExtern {
        deps.add(dottedPath(im.path))
      }
    }
  }
  val order: List[String] = newList()
  val seen: Map[String, Bool] = newMap()
  if entry.length > 0 {
    visitForInit(entry, imports, seen, order)
  } else {
    for n in names {
      visitForInit(n, imports, seen, order)
    }
  }
  order
}

func visitForInit(
  name: in String,
  imports: in Map[String, List[String]],
  seen: in Map[String, Bool],
  order: in List[String],
): Unit {
  if seen.containsKey(name) {
    return
  }
  seen[name] = true
  match mapGet(imports, name) {
    case Some(deps) -> {
      for d in deps {
        visitForInit(d, imports, seen, order)
      }
      order.add(name)
    }
    case None -> ()
  }
}

/// The codegen unit of a prebuilt package: its declarations, none of them lowered.  None, with the reason
/// reported, when its interface does not give them.
func prebuiltUnitOf(p: in PrebuiltPackage, file: in SourceFile, interner: in DefPathInterner): Option[CodegenUnit] {
  val iface = match decodeIface(p.bytes, interner) {
    case Ok(i) -> i
    case Err(why) -> {
      Console.error("error[I0010]: the interface of " + p.name + " cannot be read back: " + why)
      return None
    }
  }
  val typed = match typeDeclsOfIface(iface, interner) {
    case Ok(d) -> {
      val values: List[NValueType] = newList()
      for v in d.values {
        values.add(NValueType(name = v.name, ty = v.ty))
      }
      val impls: List[NImplSig] = newList()
      for i in d.impls {
        impls.add(NImplSig(target = i.target, iface = i.iface.id, ifaceArgs = i.ifaceArgs))
      }
      NativeDeclarations(
        types = d.types,
        externFuncs = d.externFuncs,
        ifaceFuncs = d.funcs,
        ifaceValues = values,
        ifaceImpls = impls
      )
    }
    case Err(why) -> {
      Console.error("error[I0010]: the types of " + p.name + " cannot be read from its interface: " + why)
      return None
    }
  }
  val reachable: Map[String, Bool] = newMap()
  val unit = unitOf(hoistModuleValInits(file), reachable, true, false, newList(), Some(value = typed))
  val dtors: Map[String, String] = newMap()
  for d in p.buildRecord.dtors {
    dtors[d.typeName] = d.symbol
  }
  val libs: List[String] = newList()
  for l in p.buildRecord.linkLibs {
    libs.add(l)
  }
  // A generic function is specialised from the body its interface carries, never from this unit.
  val fns: List[FunctionDecl] = newList()
  for f in unit.fns {
    if not isSome(f.generics) {
      fns.add(f)
    }
  }
  // The externs the consumer declares are declared as the archive declares them, wasm import attributes included.
  val wasmImports: List[WasmImportDecl] = newList()
  for w in p.buildRecord.wasmImports {
    wasmImports.add(
      WasmImportDecl(symbol = w.name, module = w.module, problem = "", isPromise = Str.startsWith(w.ret, "Task:"))
    )
  }
  Some(
    value = unit.copy(
      prebuilt = true,
      fns = fns,
      wasmImports = wasmImports,
      nativeDtors = dtors,
      nativeLibs = libs,
      importsStdString = false
    )
  )
}

/// Make each standard-library symbol of `record` a root of the reachability walk.  A symbol is `<pkg>.<fn>.<arity>`,
/// `<fn>` being a member's `Record.iface.method`; a module value's `mv.`, `mvf.` or `mvensure.` names its initialiser.
func rootStdSymbols(buildRecord: in NativeBuildRecord, reachable: in Map[String, Bool], worklist: in List[String]) {
  for symbol0 in buildRecord.stdSymbols {
    var symbol = symbol0
    for prefix in ["mvensure.", "mvf.", "mv."] {
      if Str.startsWith(symbol, prefix) {
        symbol = Str.substring(symbol, prefix.length)
        break
      }
    }
    var pkg = ""
    for p in buildRecord.stdPackages {
      if Str.startsWith(symbol, p + ".") and p.length > pkg.length {
        pkg = p
      }
    }
    if pkg.length == 0 {
      continue
    }
    var name = Str.substring(symbol, pkg.length + 1)
    val dot = match Str.lastIndexOf(name, ".") { case Some(d) -> d; case None -> -1 }
    if dot < 0 {
      continue
    }
    val arity = Str.substring(name, dot + 1)
    if not isSome(Parse.parseOptInt(arity)) {
      continue
    }
    name = Str.substring(name, 0, dot)
    match Str.indexOf(name, ".") {
      case Some(d) -> {
        val owner = Str.substring(name, 0, d)
        reachable[implMarker(pkg, owner)] = true
        reachable["grp:" + pkg + "." + owner] = true
      }
      case None -> ()
    }
    val id = pkg + "." + name + "/" + arity
    if not reachable.containsKey(id) {
      reachable[id] = true
      worklist.add(id)
    }
  }
}

/// `B0069` for each symbol the program refers to in a prebuilt package that its linkage table does not name: the
/// library was not built by this code generator, whatever its ABI numbers say.
func unlinkedSymbolErrors(pkg: in NPackage, loaded: in List[PrebuiltPackage]): List[String] {
  val tables: Map[String, Map[String, Bool]] = newMap()
  val unavailable: Map[String, String] = newMap()
  for p in loaded {
    tables.add(p.name, linkedSymbols(p))
    for entry in p.buildRecord.unavailable {
      match Str.indexOf(entry, "|") {
        case Some(at) -> {
          unavailable[Str.substring(entry, 0, at)] = Str.substring(entry, at + 1)
        }
        case None -> ()
      }
    }
  }
  val errors: List[String] = newList()
  for e in pkg.externDecls {
    match mapGet(unavailable, e.name) {
      case Some(why) -> errors.add("error[N0007]: '" + e.name + "' is not available on --target native: " + why)
      case None -> ()
    }
    match mapGet(pkg.owners, e.name) {
      case Some(owner) -> match mapGet(tables, owner) {
        case Some(table) -> if not table.containsKey(e.name) {
          errors.add("error[B0069]: the prebuilt library '" + owner + "' has no linkage entry for '" + e.name + "'; rebuild it")
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  errors
}

/// clang's own `llvm-ar`, which is not on PATH where LLVM is installed under a version suffix.
func llvmAr(): String {
  val args: List[String] = newList()
  args.add("-print-prog-name=llvm-ar")
  match Process.runCapture("clang", args, 60000) {
    case Ok(res) -> {
      val path = Str.trim(res.stdout)
      if res.exitCode == 0 and path.length > 0 {
        return path
      }
    }
    case Err(_) -> ()
  }
  "llvm-ar"
}

func runArchiveTool(exe: in String, args: in List[String], input: in String): Bool {
  match Process.runCapture(exe, args, 300000) {
    case Ok(res) -> {
      if res.exitCode != 0 {
        Console.error("error[N0004]: " + exe + " failed on " + input + ":")
        Console.error(res.stderr)
        return false
      }
      true
    }
    case Err(e) -> {
      Console.error("error[N0001]: " + exe + " could not be run: " + e)
      false
    }
  }
}

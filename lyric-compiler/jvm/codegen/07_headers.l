//! jvm/codegen/07_headers.l - Jvm.Codegen: the type headers (classes, fields, layouts) of a build, derived from the
//! typed IR's type declarations (docs/70 phase 4, #8894, D1615).
//!
//! The declarations are `TPackage.types` for the packages of the build and `Lyric.Iface.typeDeclsOfIface` for
//! restored and prebuilt ones, over one interner, so a header names exactly the types the lowered bodies do.
//! The erasure rules are the JVM's: a type parameter is `Object`, a `List`/`Map` is an `ArrayList`/`HashMap`,
//! a slice of a scalar is its primitive array, and a generic record or union applied to arguments is `Object`
//! except in a field of its own package (see `jvmFieldTy`), and a
//! `slice[T]` over a type parameter is `Object` in a field.  A protected or opaque type's field takes no
//! same-package exception (`jvmDataFieldTy`).
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Std.Parse
import Lyric.Parser
import Lyric.Symbols
import Lyric.Tir
import Jvm.Lowering
import Jvm.TirLower as TirLower

/// A declared type and where its class lives: `pkg` is the JVM path of its package (`Std/Http`), `cls` the class
/// (`Std/Http/HttpMethod`).
pub record JvmHeaderType {
  decl: TTypeDecl
  pkg: String
  cls: String
}

/// Every declared type of a build, by symbol id and in the order it was added.
pub record JvmHeaders {
  byId: Map[Int, JvmHeaderType]
  byClass: Map[String, JvmHeaderType]
  all: List[JvmHeaderType]
  sigs: JvmSigs
}

pub func newJvmHeaders(): JvmHeaders {
  JvmHeaders(byId = newMap(), byClass = newMap(), all = newList(), sigs = newJvmSigs())
}

/// Adds `types`, each under the package its DefPath in `interner` names.  A symbol already added keeps its first
/// entry.
pub func addJvmHeaderTypes(headers: in JvmHeaders, interner: in DefPathInterner, types: in List[TTypeDecl]): Unit {
  for d in types {
    if not headers.byId.containsKey(d.sym.id) {
      val pkg = match defPathKeyOf(interner, d.sym) {
        case Some(k) -> packageOfDefPathKey(k).replace(".", "/")
        case None -> panic("error[J028]: a type declaration has no definition path: " + d.name)
      }
      val h = JvmHeaderType(decl = d, pkg = pkg, cls = pkg + "/" + d.name)
      headers.byId.add(d.sym.id, h)
      headers.all.add(h)
      if not headers.byClass.containsKey(h.cls) {
        headers.byClass.add(h.cls, h)
      }
    }
  }
}

/// The package part of a `Pkg::Name` definition path key.
func packageOfDefPathKey(key: in String): String {
  match indexOf(key, "::") {
    case Some(at) -> substring(key, 0, at)
    case None -> key
  }
}

/// The JVM class of the type `sym`, applied to `args`.  A protected type specialised per value has one class per
/// value (`Ring__V3`, #8149), named as `Lyric.Mono` names it.
func jvmClassOfType(h: in JvmHeaderType, args: in List[Ty]): String {
  match h.decl.kind {
    case TdProtected -> h.cls + valueSuffix(args)
    case _ -> h.cls
  }
}

/// `__V<n>` for each value argument, in order.
func valueSuffix(args: in List[Ty]): String {
  var suffix = ""
  for a in args {
    suffix = suffix + oneValueSuffix(a)
  }
  suffix
}

func oneValueSuffix(a: in Ty): String {
  match a {
    case TLen(n) -> "__V" + toString(n)
    case _ -> ""
  }
}

func hasTypeArg(args: in List[Ty]): Bool {
  for a in args {
    match a {
      case TLen(_) -> ()
      case _ -> return true
    }
  }
  false
}

/// The type a signature (a parameter, a result, a `val`) declares for `t`.
pub func jvmSigTy(headers: in JvmHeaders, t: in Ty): JvmType {
  match t {
    case TPrim(_) -> primHeaderTy(t)
    case TParam(_, _) -> jvmObjectTy()
    case TNamed(sym, args) -> {
      if sym.id == -2 {
        // `buffer[T]` is a `List[List[T]]` on the JVM (D1246), so an `ArrayList`.
        JRef(className = "java/util/ArrayList")
      } else if sym.id < 0 {
        // The checker's built-in `Task[T]`, which no declaration names, is `Object` in a header.
        jvmObjectTy()
      } else {
        match mapGet(headers.byId, sym.id) {
          case Some(h) -> if hasTypeArg(args) and h.decl.typeParams.count > 0 {
            jvmObjectTy()
          } else {
            JRef(className = jvmClassOfType(h, args))
          }
          case None -> panic("error[J028]: no type declaration for a type the JVM backend builds a header from")
        }
      }
    }
    case TRefined(u, _, _, _, _, _) -> jvmSigTy(headers, u)
    case TFunc(_, _, _) -> jvmObjectTy()
    case TTuple(_) -> jvmObjectTy()
    case TNullable(_) -> jvmObjectTy()
    case TSlice(el) -> match slicePrimElemOfTy(el) {
      case Some(p) -> JArray(elem = p)
      case None -> JArray(elem = jvmObjectTy())
    }
    case TArray(_, el) -> match arrayPrimElemOfTy(el) {
      case Some(p) -> JArray(elem = p)
      case None -> JRef(className = "java/util/ArrayList")
    }
    case TExtern(host) -> if stripClrAritySuffix(host.name) == "lyric.native.NativePtr" {
      JLong
    } else {
      JRef(className = stripClrAritySuffix(host.name).replace(".", "/"))
    }
    case TNever -> JVoid
    case TException -> JRef(className = "java/lang/Throwable")
    case TLen(_) -> jvmObjectTy()
  }
}

func jvmObjectTy(): JvmType {
  JRef(className = "java/lang/Object")
}

func primHeaderTy(t: in Ty): JvmType {
  match TirLower.jvmTypeOfTy(t) {
    case Some(j) -> j
    case None -> jvmObjectTy()
  }
}

func slicePrimElemOfTy(el: in Ty): Option[JvmType] {
  match el {
    case TPrim(k) -> match k { case TPUnit -> None; case TPString -> None; case _ -> TirLower.jvmTypeOfTy(el) }
    case TRefined(u, _, _, _, _, _) -> slicePrimElemOfTy(u)
    case _ -> None
  }
}

func arrayPrimElemOfTy(el: in Ty): Option[JvmType] {
  slicePrimElemOfTy(el)
}

/// Whether a type argument holds a scalar whose meaning its runtime carrier does not tell (`UInt`, `ULong`, `Char`,
/// `Byte`), at any depth: `Lyric.Tir.Mono`'s divergence test.
func divergentTy(t: in Ty): Bool {
  match t {
    case TPrim(k) -> match k {
      case TPUInt -> true
      case TPULong -> true
      case TPChar -> true
      case TPByte -> true
      case _ -> false
    }
    case TNamed(_, args) -> anyDivergent(args)
    case TExtern(host) -> anyDivergent(host.args)
    case TNullable(i) -> divergentTy(i)
    case TSlice(e) -> divergentTy(e)
    case TArray(_, e) -> divergentTy(e)
    case TTuple(xs) -> anyDivergent(xs)
    case _ -> false
  }
}

func anyDivergent(ts: in List[Ty]): Bool {
  for t in ts {
    if divergentTy(t) {
      return true
    }
  }
  false
}

/// The type a field of a record or union case of the package `pkg` declares for `t`.  It differs from a signature in
/// one way: a generic record or union of the same package applied to arguments is its raw class, unless an argument
/// is divergent (the value may then be an instance class of its own, D1540, #10291).  A `Unit` field is an `Object`.
pub func jvmFieldTy(headers: in JvmHeaders, pkg: in String, t: in Ty): JvmType {
  val sig = match t {
    case TNamed(sym, args) -> if sym.id >= 0 and hasTypeArg(args) {
      match mapGet(headers.byId, sym.id) {
        case Some(h) -> if h.pkg == pkg and isRecordOrUnion(h.decl) {
          if anyDivergent(args) {
            jvmObjectTy()
          } else {
            JRef(className = h.cls)
          }
        } else {
          jvmSigTy(headers, t)
        }
        case None -> jvmSigTy(headers, t)
      }
    } else {
      jvmSigTy(headers, t)
    }
    // D1521: a `slice[T]` over a type parameter is an `Object` slot, a `byte[]` or an `Object[]` at run time.
    case TSlice(el) -> match el { case TParam(_, _) -> jvmObjectTy(); case _ -> jvmSigTy(headers, t) }
    case _ -> jvmSigTy(headers, t)
  }
  unitStorageType(sig)
}

func isRecordOrUnion(d: in TTypeDecl): Bool {
  match d.kind {
    case TdRecord(_, _, _) -> true
    case TdUnion -> true
    case _ -> false
  }
}

/// The JVM name of a case field: a positional field, `_<i>` in the typed IR, is `field<i>` in the class.
pub func jvmCaseFieldName(name: in String, index: in Int): String {
  if name == "_" + toString(index) {
    "field" + toString(index)
  } else {
    name
  }
}

/// The type a field of a protected or opaque type declares for `t`.  Unlike a record's, a generic type of the same
/// package applied to arguments is `Object`.
pub func jvmDataFieldTy(headers: in JvmHeaders, t: in Ty): JvmType {
  val sig = match t {
    // D1521: a `slice[T]` over a type parameter is an `Object` slot, a `byte[]` or an `Object[]` at run time.
    case TSlice(el) -> match el { case TParam(_, _) -> jvmObjectTy(); case _ -> jvmSigTy(headers, t) }
    case _ -> jvmSigTy(headers, t)
  }
  unitStorageType(sig)
}

/// The data fields of a protected or opaque type, in declaration order.
pub func jvmDataLayoutOf(headers: in JvmHeaders, fields: in List[TFieldDecl]): List[JvmCaseField] {
  val res: List[JvmCaseField] = newList()
  for f in fields {
    res.add(JvmCaseField(name = f.name, ty = jvmDataFieldTy(headers, f.ty)))
  }
  res
}

/// Adds the class of each opaque type with a representation to `into`: reads of its fields go through accessors.
pub func addJvmOpaqueClasses(headers: in JvmHeaders, into: in Map[String, Bool]): Unit {
  for h in headers.all {
    match h.decl.kind {
      case TdOpaque(hasBody, _, _) -> if hasBody and not into.containsKey(h.cls) { into.add(h.cls, true) }
      case _ -> ()
    }
  }
}

/// Registers the field layout of each record, union case, protected type and opaque type with a representation of
/// the build into `into`, by class name; a class already there keeps its entry.
pub func registerJvmTypeLayouts(headers: in JvmHeaders, into: in Map[String, List[JvmCaseField]]): Unit {
  for h in headers.all {
    match h.decl.kind {
      case TdRecord(_, _, _) -> if not into.containsKey(h.cls) {
        into.add(h.cls, jvmLayoutOf(headers, h.pkg, h.decl.fields))
      }
      case TdUnion -> {
        for c in h.decl.cases {
          val caseClass = h.cls + "$" + c.name
          if not into.containsKey(caseClass) {
            into.add(caseClass, jvmLayoutOf(headers, h.pkg, c.fields))
          }
        }
      }
      case TdProtected -> if not into.containsKey(h.cls) { into.add(h.cls, jvmDataLayoutOf(headers, h.decl.fields)) }
      case TdOpaque(hasBody, _, _) -> if hasBody and not into.containsKey(h.cls) {
        into.add(h.cls, jvmDataLayoutOf(headers, h.decl.fields))
      }
      case _ -> ()
    }
  }
}

/// Registers the layout of each per-value class (`Ring__V3`, #8149) of the protected types `file` holds after the
/// middle end, which no declaration names; a class already there keeps its entry.
pub func registerJvmProtectedSpecLayouts(
  headers: in JvmHeaders,
  file: in SourceFile,
  into: in Map[String, List[JvmCaseField]],
): Unit {
  val pkg = joinSegments(file.packageDecl.path.segments, "/")
  for it in file.items {
    match it.kind {
      case IProtected(d) -> if d.name.contains("__V") {
        val h = jvmProtectedHeader(headers, pkg, d.name)
        if not into.containsKey(h.cls) {
          into.add(h.cls, jvmDataLayoutOf(headers, h.decl.fields))
        }
      }
      case _ -> ()
    }
  }
}

/// A class name ending in one `__V<n>`, split.
pub record ValueSuffix {
  base: String
  value: Int
}

/// `name` without its last `__V<n>`, and `n`; None when it does not end in one.
pub func splitValueSuffix(name: in String): Option[ValueSuffix] {
  match lastIndexOf(name, "__V") {
    case None -> None
    case Some(cut) -> {
      val digits = name.substring(cut + 3, name.length - cut - 3)
      if cut == 0 or digits.length == 0 {
        return None
      }
      var i = 0
      var n = 0
      while i < digits.length {
        val ch = digits[i]
        if ch < '0' or ch > '9' {
          return None
        }
        n = n * 10 + (ch.toInt() - '0'.toInt())
        i = i + 1
      }
      Some(value = ValueSuffix(base = substring(name, 0, cut), value = n))
    }
  }
}

func valueParamCount(d: in TTypeDecl): Int {
  var n = 0
  for tp in d.typeParams {
    if isValueParam(tp) {
      n = n + 1
    }
  }
  n
}

/// The declaration of the protected type the class `name` of the package `pkg` is built from: the declared type, or
/// for a per-value class (`Ring__V3`, one `__V<n>` per value parameter) the declared type with those values.
pub func jvmProtectedHeader(headers: in JvmHeaders, pkg: in String, name: in String): JvmHeaderType {
  val cls = pkg + "/" + name
  match mapGet(headers.byClass, cls) {
    case Some(h) -> return h
    case None -> ()
  }
  // A declared name may hold `__V` itself, so the value suffixes are peeled from the end until what is left is a
  // declared type that takes exactly that many values.
  val values: List[Int] = newList()
  var cur = name
  var found: Option[JvmHeaderType] = None
  while isNone(found) {
    match splitValueSuffix(cur) {
      case None -> panic("error[J030]: the class " + cls + " names no declared type")
      case Some(part) -> {
        values.add(part.value)
        cur = part.base
        match mapGet(headers.byClass, pkg + "/" + cur) {
          case Some(h) -> if valueParamCount(h.decl) == values.count { found = Some(value = h) }
          case None -> ()
        }
      }
    }
  }
  val base = match found {
    case Some(h) -> h
    case None -> panic("error[J030]: the class " + cls + " names no declared type")
  }
  val args: List[Ty] = newList()
  var next = values.count - 1
  var i = 0
  for tp in base.decl.typeParams {
    if isValueParam(tp) {
      args.add(TLen(n = values[next]))
      next = next - 1
    } else {
      args.add(TParam(owner = base.decl.sym, index = i))
    }
    i = i + 1
  }
  match instantiateTypeDecl(base.decl, args) {
    case Ok(inst) -> JvmHeaderType(decl = inst, pkg = base.pkg, cls = cls)
    case Err(e) -> panic("error[J030]: " + cls + ": " + e)
  }
}

func jvmLayoutOf(headers: in JvmHeaders, pkg: in String, fields: in List[TFieldDecl]): List[JvmCaseField] {
  val res: List[JvmCaseField] = newList()
  var i = 0
  for f in fields {
    res.add(JvmCaseField(name = jvmCaseFieldName(f.name, i), ty = jvmFieldTy(headers, pkg, f.ty)))
    i = i + 1
  }
  res
}

func isValueParam(tp: in TTypeParam): Bool {
  match tp.valueTy {
    case Some(_) -> true
    case None -> false
  }
}

/// The declaration behind the class `cls`, which the code generator is about to emit.
pub func jvmHeaderOfClass(headers: in JvmHeaders, cls: in String): JvmHeaderType {
  match mapGet(headers.byClass, cls) {
    case Some(h) -> h
    case None -> panic("error[J028]: no type declaration for the class " + cls)
  }
}

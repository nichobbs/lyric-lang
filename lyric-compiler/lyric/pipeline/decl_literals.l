//! The conversions the type checker recorded in declaration-level
//! expressions: the initialisers of module values and constants, and the
//! defaults of parameters and fields (#7811, #7841, D155).  Function bodies
//! are built from the typed IR, which applies them itself; the backends still
//! read these declaration expressions from the file, so a literal adopted as
//! a `Byte`, `UInt`, `ULong` or `Float` is suffixed here, and a widened value
//! becomes its conversion call (docs/70 phase 3c, D1592).
package Lyric.Pipeline

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator
import Lyric.TypeChecker

/// `file` with every declaration-level expression `sym` recorded a
/// conversion for rewritten to spell it.  `file` must be the file the check
/// that filled `sym` saw.
pub func pipeLowerDeclConversions(file: in SourceFile, sym: in SymbolTable): SourceFile {
  if sym.argConversionSites.count == 0 {
    return file
  }
  val pending: Map[String, ArgConversionSite] = newMap()
  for k in mapKeys(sym.argConversionSites) {
    match mapGet(sym.argConversionSites, k) {
      case Some(site) -> pending.add(k, site)
      case None -> ()
    }
  }
  val items: List[Item] = newList()
  for it in file.items {
    items.add(it.copy(kind = declConversionsInKind(pending, it.kind)))
  }
  SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = items,
    span = file.span
  )
}

// A site is taken once: a synthesised expression can share its source
// expression's span.
func declConversion(pending: in Map[String, ArgConversionSite], e: in Expr): Expr {
  mapExpr(e, { x: Expr -> declConversionAt(pending, x) })
}

func declConversionAt(pending: in Map[String, ArgConversionSite], e: in Expr): Expr {
  val key = recordCopySiteKey(e.span)
  match mapGet(pending, key) {
    case None -> e
    case Some(conv) -> {
      pending.remove(key)
      if conv.method == floatLiteralSiteMethod() {
        return float32LiteralExpr(e)
      }
      match intLiteralSiteSuffix(conv.method) {
        case Some(sfx) -> suffixedIntLiteralExpr(e, sfx)
        case None -> {
          val noArgs: List[CallArg] = newList()
          Expr(
            kind = ECall(fn = Expr(kind = EMember(receiver = e, memberName = conv.method), span = e.span), args = noArgs),
            span = e.span
          )
        }
      }
    }
  }
}

// An unsuffixed float literal found where a `Float` is required, as its
// `f32` form holding the binary32 value (D155).
func float32LiteralExpr(e: in Expr): Expr {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LFloat(v, _, raw) -> Expr(
        kind = ELiteral(
          lit = LFloat(
            value = float32LiteralValue(raw, v),
            suffix = F32,
            raw = raw
          )
        ),
        span = e.span
      )
      case _ -> e
    }
    case EPrefix(op, operand) -> Expr(kind = EPrefix(op = op, operand = float32LiteralExpr(operand)), span = e.span)
    case EParen(inner) -> Expr(kind = EParen(inner = float32LiteralExpr(inner)), span = e.span)
    case _ -> e
  }
}

// An unsuffixed integer literal found where a `Byte`, `UInt` or `ULong` is
// required, given that type's suffix (#7841).
func suffixedIntLiteralExpr(e: in Expr, sfx: in IntSuffix): Expr {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, _, raw) -> Expr(
        kind = ELiteral(
          lit = LInt(
            value = v,
            suffix = sfx,
            raw = raw + intSuffixSpelling(sfx)
          )
        ),
        span = e.span
      )
      case _ -> e
    }
    case EParen(inner) -> Expr(kind = EParen(inner = suffixedIntLiteralExpr(inner, sfx)), span = e.span)
    case _ -> e
  }
}

func intSuffixSpelling(sfx: in IntSuffix): String {
  match sfx {
    case U8 -> "u8"
    case U16 -> "u16"
    case U32 -> "u32"
    case U64 -> "u64"
    case I8 -> "i8"
    case I16 -> "i16"
    case I32 -> "i32"
    case I64 -> "i64"
    case NoIntSuffix -> ""
  }
}

func declParamConversions(pending: in Map[String, ArgConversionSite], params: in List[Param]): List[Param] {
  val rewritten: List[Param] = newList()
  for p in params {
    match p.dflt {
      case Some(d) -> rewritten.add(p.copy(dflt = Some(value = declConversion(pending, d))))
      case None -> rewritten.add(p)
    }
  }
  rewritten
}

func declOptConversion(pending: in Map[String, ArgConversionSite], d: in Option[Expr]): Option[Expr] {
  match d {
    case Some(e) -> Some(value = declConversion(pending, e))
    case None -> None
  }
}

func declFieldConversion(pending: in Map[String, ArgConversionSite], fd: in FieldDecl): FieldDecl {
  fd.copy(dflt = declOptConversion(pending, fd.dflt))
}

func declFunctionConversions(pending: in Map[String, ArgConversionSite], fn: in FunctionDecl): FunctionDecl {
  fn.copy(params = declParamConversions(pending, fn.params))
}

func declRecordConversions(pending: in Map[String, ArgConversionSite], decl: in RecordDecl): RecordDecl {
  val members: List[RecordMember] = newList()
  for m in decl.members {
    match m {
      case RMField(fd) -> members.add(RMField(field = declFieldConversion(pending, fd)))
      case RMFunc(fn) -> members.add(RMFunc(fn = declFunctionConversions(pending, fn)))
      case RMInvariant(_) -> members.add(m)
    }
  }
  decl.copy(members = members)
}

func declConversionsInKind(pending: in Map[String, ArgConversionSite], kind: in ItemKind): ItemKind {
  match kind {
    case IConst(decl) -> IConst(decl = decl.copy(init = declConversion(pending, decl.init)))
    case IVal(decl) -> IVal(decl = decl.copy(init = declConversion(pending, decl.init)))
    case IFunc(decl) -> IFunc(decl = declFunctionConversions(pending, decl))
    case IRecord(decl) -> IRecord(decl = declRecordConversions(pending, decl))
    case IExposedRec(decl) -> IExposedRec(decl = declRecordConversions(pending, decl))
    case IImpl(decl) -> {
      val members: List[ImplMember] = newList()
      for m in decl.members {
        match m {
          case IMplFunc(fn) -> members.add(IMplFunc(fn = declFunctionConversions(pending, fn)))
          case IMplAssoc(_) -> members.add(m)
        }
      }
      IImpl(decl = decl.copy(members = members))
    }
    case IInterface(decl) -> {
      val members: List[InterfaceMember] = newList()
      for m in decl.members {
        match m {
          case IMFunc(fn) -> members.add(IMFunc(fn = declFunctionConversions(pending, fn)))
          case IMSig(sig) -> members.add(IMSig(sig = sig.copy(params = declParamConversions(pending, sig.params))))
          case IMAssoc(_) -> members.add(m)
        }
      }
      IInterface(decl = decl.copy(members = members))
    }
    case IOpaque(decl) -> {
      val members: List[OpaqueMember] = newList()
      for m in decl.members {
        match m {
          case OMField(fd) -> members.add(OMField(field = declFieldConversion(pending, fd)))
          case OMInvariant(_) -> members.add(m)
        }
      }
      IOpaque(decl = decl.copy(members = members))
    }
    case IProtected(decl) -> {
      val members: List[ProtectedMember] = newList()
      for m in decl.members {
        match m {
          case PMField(pf) -> match pf {
            case PFVar(nm, ty, init, docs, anns, sp) -> members.add(
              PMField(
                field = PFVar(
                  name = nm,
                  ty = ty,
                  init = declOptConversion(
                    pending,
                    init
                  ),
                  docComments = docs,
                  annotations = anns,
                  span = sp
                )
              )
            )
            case PFLet(nm, ty, init, docs, anns, sp) -> members.add(
              PMField(
                field = PFLet(
                  name = nm,
                  ty = ty,
                  init = declOptConversion(
                    pending,
                    init
                  ),
                  docComments = docs,
                  annotations = anns,
                  span = sp
                )
              )
            )
            case PFImmutable(fd) -> members.add(
              PMField(
                field = PFImmutable(field = declFieldConversion(pending, fd))
              )
            )
          }
          case PMEntry(ed) -> members.add(PMEntry(entryDecl = ed.copy(params = declParamConversions(pending, ed.params))))
          case PMFunc(fn) -> members.add(PMFunc(fn = declFunctionConversions(pending, fn)))
          case PMInvariant(_) -> members.add(m)
        }
      }
      IProtected(decl = decl.copy(members = members))
    }
    case _ -> kind
  }
}

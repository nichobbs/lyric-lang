//! lyric/annotation_meta_emit.l — Lyric.AnnotationMetaEmit package.
//!
//! Compile-time half of the custom-annotation runtime-metadata capability
//! (#6866, D-progress-941). Walks a parsed `SourceFile`'s `config { }`
//! blocks and serializes every field annotation (name + args) to a small
//! JSON array, embedded as a `Lyric.AnnotationMeta`[.`<Pkg>`] resource
//! alongside the package interface (`Msil.Bridge`'s
//! `embedLyricAnnotationMeta` / `Jvm.Bridge`'s `annotationMetaZipEntry`).
//!
//! Unlike the package interface, this schema is NOT self-hashed: the hash
//! lets a DOWNSTREAM CONSUMER verify a dependency's interface wasn't
//! corrupted or edited across a package boundary (I0013). Annotation metadata
//! has no such boundary — per D-progress-941's design, it is read back only by the
//! runtime reader (docs/6866 PR 2) locating and parsing ITS OWN assembly's
//! resource, never a dependency's. A future second consumer that needs
//! tamper detection can add a format-version + hash field then; starting
//! unversioned avoids emitting protocol machinery no one reads yet.
//!
//! Public entry points:
//!   collectAnnotatedFields(file): List[AnnotatedField]
//!   emitAnnotationMetaJson(fields): String
package Lyric.AnnotationMetaEmit

import Std.Core
import Std.Collections
import Std.String
import Std.Json
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// §1. Data model
// ─────────────────────────────────────────────────────────────────────────────
/// One annotation found on one `config { }` field.  `argName` is `""` for a
/// positional (`ALiteral`) or bare (`ABare`) arg — `argKind` distinguishes
/// the two: `"bare"` for `ABare` (where `argValue` carries the bare
/// identifier itself), `"call"` for a nested `name(...)` argument (only the
/// head name is recorded; config-field annotations do not use them), one of `"string"`/`"int"`/`"bool"`/`"ident"` for a
/// `AAName`/`ALiteral` value, matching `AnnotationValue`'s four cases.
pub record AnnotatedArg {
  argName: String
  argKind: String
  argValue: String
}

pub record AnnotatedField {
  packageName: String
  configName: String
  fieldName: String
  annotationName: String
  envVar: String
  args: List[AnnotatedArg]
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Collection — walk `config { }` blocks for field annotations
// ─────────────────────────────────────────────────────────────────────────────
func dottedAnnotationName(a: in Annotation): String {
  var s = ""
  var i = 0
  while i < a.name.segments.count {
    if i > 0 {
      s = s + "."
    }
    s = s + a.name.segments[i]
    i = i + 1
  }
  s
}

func annotationValueKind(v: in AnnotationValue): String {
  match v {
    case AVInt(_, _) -> "int"
    case AVString(_, _) -> "string"
    case AVBool(_, _) -> "bool"
    case AVIdent(_, _) -> "ident"
  }
}

func annotationValueString(v: in AnnotationValue): String {
  match v {
    case AVInt(n, _) -> n.toString()
    case AVString(s, _) -> s
    case AVBool(b, _) -> if b then "true" else "false"
    case AVIdent(s, _) -> s
  }
}

func collectArgs(anns: in Annotation): List[AnnotatedArg] {
  val acc: List[AnnotatedArg] = newList()
  var i = 0
  while i < anns.args.count {
    match anns.args[i] {
      case AAName(name, value, _) -> acc.add(
        AnnotatedArg(
          argName = name,
          argKind = annotationValueKind(value),
          argValue = annotationValueString(value)
        )
      )
      case ABare(name, _) -> acc.add(AnnotatedArg(argName = "", argKind = "bare", argValue = name))
      case AACall(name, _, _) -> acc.add(AnnotatedArg(argName = "", argKind = "call", argValue = name))
      case ALiteral(value, _) -> acc.add(
        AnnotatedArg(
          argName = "",
          argKind = annotationValueKind(value),
          argValue = annotationValueString(value)
        )
      )
    }
    i = i + 1
  }
  acc
}

/// The name of the `config` block the weave adds for aspect `aspectName`; its fields read
/// `LYRIC_ASPECT_<NAME>_<FIELD>` (docs/26 section 8).
pub func aspectConfigBlockName(aspectName: in String): String {
  "__aspect_" + aspectName
}

/// The environment variable a `config { }` field reads at initialisation
/// (D046, docs/25 section 3): `LYRIC_CONFIG_<PKG>_<BLOCK>_<FIELD>`, dots in the
/// package name becoming underscores, everything upper-cased.  This is the same
/// name the MSIL and JVM config initialisers derive; it doubles as the key of
/// the config-override seam (D230), so the runtime reader takes it from this
/// document instead of re-deriving it.
pub func configEnvVarName(packageName: in String, blockName: in String, fieldName: in String): String {
  if blockName.startsWith(aspectConfigBlockName("")) {
    val prefix = aspectConfigBlockName("")
    val aspect = blockName.substring(prefix.length, blockName.length - prefix.length)
    return "LYRIC_ASPECT_" + aspect.toUpper() + "_" + fieldName.toUpper()
  }
  "LYRIC_CONFIG_" + packageName.replace(".", "_").toUpper() + "_" + blockName.toUpper() + "_" + fieldName.toUpper()
}

func joinPackageName(file: in SourceFile): String {
  var s = ""
  var i = 0
  while i < file.packageDecl.path.segments.count {
    if i > 0 {
      s = s + "."
    }
    s = s + file.packageDecl.path.segments[i]
    i = i + 1
  }
  s
}

func collectFieldAnnotations(packageName: in String, configName: in String, field: in ConfigField): List[AnnotatedField] {
  val acc: List[AnnotatedField] = newList()
  var i = 0
  while i < field.annotations.count {
    val a = field.annotations[i]
    acc.add(
      AnnotatedField(
        packageName = packageName,
        configName = configName,
        fieldName = field.name,
        annotationName = dottedAnnotationName(a),
        envVar = configEnvVarName(packageName, configName, field.name),
        args = collectArgs(a)
      )
    )
    i = i + 1
  }
  acc
}

/// Every `(config, field, annotation, args)` tuple in `file`'s `config { }`
/// blocks, in source order. Empty list when the file declares no
/// annotated config fields (the common case) — callers still embed the
/// resource with an empty JSON array rather than omitting it, so a reader
/// never has to distinguish "no resource" from "no annotated fields".
pub func collectAnnotatedFields(file: in SourceFile): List[AnnotatedField] {
  val acc: List[AnnotatedField] = newList()
  val packageName = joinPackageName(file)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IConfig(decl) -> {
        var fi = 0
        while fi < decl.fields.count {
          val found = collectFieldAnnotations(packageName, decl.name, decl.fields[fi])
          var fj = 0
          while fj < found.count {
            acc.add(found[fj])
            fj = fj + 1
          }
          fi = fi + 1
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. JSON serialization — hand-rolled (`Std.Json` is a parser, not a
// serializer).
// ─────────────────────────────────────────────────────────────────────────────
func jsonString(s: in String): String {
  Std.Json.encodeString(s)
}

// A `(key, alreadySerializedValue)` pair for `jsonObject` below.  A plain
// record instead of a `(String, String)` tuple in a `List` — the latter
// pattern (list-of-tuples with inline tuple-literal `.add` + destructuring
// `val (k, v) = ...`) is a known trigger for a self-hosted MSIL emitter
// IL-validity bug (#3943; caught by the `ilverify-required` CI gate on this
// exact code before this rewrite — `StackUnexpected: found 'object',
// expected 'string'`), not something this package's own logic does wrong.
record JsonField {
  key: String
  value: String
}

func jsonObject(fields: in List[JsonField]): String {
  if fields.count == 0 {
    "{}"
  } else {
    var buf = "{"
    var i = 0
    while i < fields.count {
      if i > 0 {
        buf = buf + ","
      }
      buf = buf + jsonString(fields[i].key) + ":" + fields[i].value
      i = i + 1
    }
    buf + "}"
  }
}

func jsonArray(items: in List[String]): String {
  if items.count == 0 {
    "[]"
  } else {
    var buf = "["
    var i = 0
    while i < items.count {
      if i > 0 {
        buf = buf + ","
      }
      buf = buf + items[i]
      i = i + 1
    }
    buf + "]"
  }
}

func emitArg(a: in AnnotatedArg): String {
  val fields: List[JsonField] = newList()
  fields.add(JsonField(key = "name", value = jsonString(a.argName)))
  fields.add(JsonField(key = "kind", value = jsonString(a.argKind)))
  fields.add(JsonField(key = "value", value = jsonString(a.argValue)))
  jsonObject(fields)
}

func emitArgs(args: in List[AnnotatedArg]): String {
  val items: List[String] = newList()
  for a in args.toArray() {
    items.add(emitArg(a))
  }
  jsonArray(items)
}

func emitField(f: in AnnotatedField): String {
  val fields: List[JsonField] = newList()
  fields.add(JsonField(key = "package", value = jsonString(f.packageName)))
  fields.add(JsonField(key = "config", value = jsonString(f.configName)))
  fields.add(JsonField(key = "field", value = jsonString(f.fieldName)))
  fields.add(JsonField(key = "annotation", value = jsonString(f.annotationName)))
  fields.add(JsonField(key = "envVar", value = jsonString(f.envVar)))
  fields.add(JsonField(key = "args", value = emitArgs(f.args)))
  jsonObject(fields)
}

/// Serialize `fields` to the `Lyric.AnnotationMeta` JSON payload: a bare
/// JSON array of `{package, config, field, annotation, envVar, args: [{name, kind, value}]}`
/// objects, in the order `collectAnnotatedFields` returned them.
pub func emitAnnotationMetaJson(fields: in List[AnnotatedField]): String {
  val items: List[String] = newList()
  for f in fields.toArray() {
    items.add(emitField(f))
  }
  jsonArray(items)
}

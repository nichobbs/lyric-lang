//! Search.Fakes — in-memory Elasticsearch and Meilisearch servers that keep
//! state, for running `Testing.Conformance.Search` against `lyric-search`'s two
//! HTTP backends (`lyric-search/conformance/`).
//!
//! This file is what the two engines share: the documents and indexes they
//! hold, text analysis (lowercase words), filter and sort evaluation, and a
//! few JSON helpers.  `fake_elasticsearch.l` and `fake_meilisearch.l` hold each
//! engine's routes, request bodies and response shapes.
//!
//! What they model, because the contract depends on it: Elasticsearch makes a
//! write visible to `_search` only after a refresh (`?refresh=true|wait_for` on
//! the write, or `POST /{index}/_refresh`), while reading a document by id is
//! real time; Meilisearch applies a write as an asynchronous task that has
//! finished only once `GET /tasks/{uid}` says so, and refuses a filter or sort
//! on an attribute the index has not declared `filterableAttributes` /
//! `sortableAttributes`.  What they do not model is listed in
//! `lyric-search/conformance/README.md`: analyzers beyond lowercase word
//! splitting, relevance scoring, typo tolerance, mapping validation and
//! highlighting.
@runtime_checked
@io
package Search.Fakes

import Std.Core
import Std.Collections
import Std.Json
import Std.Char
import Std.String as Str
import Std.Parse

/// One stored document: its id and its string fields.
@stable(since = "0.1")
pub record FakeDoc {
  id: String
  fields: Map[String, String]
}

/// One index.  `docs` is the live set (what a read by id sees); `snapshot` is
/// what search sees (Elasticsearch refreshes it, Meilisearch keeps the two
/// equal).  `filterable` and `sortable` are Meilisearch's attribute
/// declarations.
@stable(since = "0.1")
pub ref record FakeIndex {
  name: String
  var docs: List[FakeDoc]
  var snapshot: List[FakeDoc]
  var filterable: List[String]
  var sortable: List[String]
  var versions: Map[String, Int]
}

/// A Meilisearch task: `kind` is `create`, `settings`, `add`, `delete-doc` or
/// `delete-index`; `body` is the request body, `docId` the document to delete.
@stable(since = "0.1")
pub ref record FakeTask {
  uid: Int
  kind: String
  index: String
  body: String
  docId: String
  var status: String
  var error: String
}

/// A fake engine's state.  `reset` empties it between conformance cases.
@stable(since = "0.1")
pub ref record FakeEngine {
  var indexes: List[FakeIndex]
  var tasks: List[FakeTask]
  var nextTask: Int
  var requests: Int
}

/// A new, empty engine.
@stable(since = "0.1")
pub func newFakeEngine(): FakeEngine {
  return FakeEngine(indexes = newList(), tasks = newList(), nextTask = 0, requests = 0)
}

/// Forget every index and task: a fresh backend for the next case.
@stable(since = "0.1")
pub func resetEngine(e: in FakeEngine): Unit {
  e.indexes = newList()
  e.tasks = newList()
  e.nextTask = 0
  e.requests = 0
}

/// A filter clause the engine understood: `op` is `eq`, `gt`, `gte`, `lt`,
/// `lte` or `contains`.
@stable(since = "0.1")
pub record FakeFilter {
  field: String
  op: String
  value: String
}

/// A sort clause.
@stable(since = "0.1")
pub record FakeSort {
  field: String
  descending: Bool
}

// ─── Indexes ─────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub func findIndex(e: in FakeEngine, name: in String): Option[FakeIndex] {
  for ix in e.indexes.toArray() {
    if ix.name == name {
      return Some(value = ix)
    }
  }
  return None
}

@stable(since = "0.1")
pub func createIndex(e: in FakeEngine, name: in String): FakeIndex {
  val ix = FakeIndex(
    name = name,
    docs = newList(),
    snapshot = newList(),
    filterable = newList(),
    sortable = newList(),
    versions = newMap()
  )
  e.indexes.add(ix)
  return ix
}

@stable(since = "0.1")
pub func dropIndex(e: in FakeEngine, name: in String): Unit {
  val kept: List[FakeIndex] = newList()
  for ix in e.indexes.toArray() {
    if ix.name != name {
      kept.add(ix)
    }
  }
  e.indexes = kept
}

/// The index called `name`, created empty when there is none (both engines
/// create an index when the first document is written to it).
@stable(since = "0.1")
pub func indexOrCreate(e: in FakeEngine, name: in String): FakeIndex {
  match findIndex(e, name) {
    case Some(ix) -> return ix
    case None -> return createIndex(e, name)
  }
}

@stable(since = "0.1")
pub func findDoc(docs: in List[FakeDoc], id: in String): Option[FakeDoc] {
  for d in docs.toArray() {
    if d.id == id {
      return Some(value = d)
    }
  }
  return None
}

// A copy of `docs` with `doc` stored under its id: replaced in place when the
// id is there, appended otherwise.  True in the second slot of the result's
// `existed`.
@stable(since = "0.1")
pub func withDoc(docs: in List[FakeDoc], doc: in FakeDoc): List[FakeDoc] {
  val acc: List[FakeDoc] = newList()
  var placed = false
  for d in docs.toArray() {
    if d.id == doc.id {
      acc.add(doc)
      placed = true
    } else {
      acc.add(d)
    }
  }
  if not placed {
    acc.add(doc)
  }
  return acc
}

@stable(since = "0.1")
pub func withoutDoc(docs: in List[FakeDoc], id: in String): List[FakeDoc] {
  val acc: List[FakeDoc] = newList()
  for d in docs.toArray() {
    if d.id != id {
      acc.add(d)
    }
  }
  return acc
}

@stable(since = "0.1")
pub func copyDocs(docs: in List[FakeDoc]): List[FakeDoc] {
  val acc: List[FakeDoc] = newList()
  for d in docs.toArray() {
    acc.add(d)
  }
  return acc
}

@stable(since = "0.1")
pub func stringListHas(items: in List[String], wanted: in String): Bool {
  for it in items.toArray() {
    if it == wanted {
      return true
    }
  }
  return false
}

// ─── Text ────────────────────────────────────────────────────────────────────
/// The lowercase words of `text`: runs of ASCII letters and digits.
@stable(since = "0.1")
pub func words(text: in String): List[String] {
  val acc: List[String] = newList()
  var current = ""
  var i = 0
  while i < text.length {
    val c = Str.charAtOrReplacement(text, i)
    if isAsciiLetterOrDigit(c) {
      current = current + Str.toLower(text.substring(i, 1))
    } else {
      if current.length > 0 {
        acc.add(current)
        current = ""
      }
    }
    i = i + 1
  }
  if current.length > 0 {
    acc.add(current)
  }
  return acc
}

/// The words of every field of `doc`.
@stable(since = "0.1")
pub func docWords(doc: in FakeDoc): List[String] {
  val acc: List[String] = newList()
  for e in mapEntries(doc.fields) {
    for w in words(e.value).toArray() {
      acc.add(w)
    }
  }
  return acc
}

/// The value of `field` in `doc`, or None.
@stable(since = "0.1")
pub func fieldOf(doc: in FakeDoc, field: in String): Option[String] {
  if field == "id" {
    return Some(value = doc.id)
  }
  if doc.fields.containsKey(field) {
    return Some(value = doc.fields[field])
  }
  return None
}

// Compare as numbers when both sides are, else as strings.
func compareValues(a: in String, b: in String): Int {
  match parseOptDouble(a) {
    case Some(x) -> {
      match parseOptDouble(b) {
        case Some(y) -> {
          if x < y {
            return -1
          }
          if x > y {
            return 1
          }
          return 0
        }
        case None -> ()
      }
    }
    case None -> ()
  }
  return Str.compare(a, b)
}

/// Whether `doc` satisfies `f`.  `containsAsSubstring` picks Meilisearch's
/// `CONTAINS` (a substring) over Elasticsearch's `match` (any shared word).
@stable(since = "0.1")
pub func filterHolds(doc: in FakeDoc, f: in FakeFilter, containsAsSubstring: in Bool): Bool {
  match fieldOf(doc, f.field) {
    case None -> return false
    case Some(v) -> {
      if f.op == "eq" {
        return v == f.value
      }
      if f.op == "gt" {
        return compareValues(v, f.value) > 0
      }
      if f.op == "gte" {
        return compareValues(v, f.value) >= 0
      }
      if f.op == "lt" {
        return compareValues(v, f.value) < 0
      }
      if f.op == "lte" {
        return compareValues(v, f.value) <= 0
      }
      if f.op == "contains" {
        if containsAsSubstring {
          return Str.contains(Str.toLower(v), Str.toLower(f.value))
        }
        val have = words(v)
        for w in words(f.value).toArray() {
          if stringListHas(have, w) {
            return true
          }
        }
        return false
      }
      return false
    }
  }
}

/// `docs` ordered by `sorts` (stable: ties keep their order; a document
/// without the field sorts last).
@stable(since = "0.1")
pub func sortDocs(docs: in List[FakeDoc], sorts: in List[FakeSort]): List[FakeDoc] {
  val acc = copyDocs(docs)
  if sorts.count == 0 {
    return acc
  }
  var i = 1
  while i < acc.count {
    var j = i
    while j > 0 and docOrderedAfter(acc[j - 1], acc[j], sorts) {
      val t = acc[j]
      acc[j] = acc[j - 1]
      acc[j - 1] = t
      j = j - 1
    }
    i = i + 1
  }
  return acc
}

// True when `a` must come after `b`.
func docOrderedAfter(a: in FakeDoc, b: in FakeDoc, sorts: in List[FakeSort]): Bool {
  for s in sorts.toArray() {
    val av = fieldOf(a, s.field)
    val bv = fieldOf(b, s.field)
    match av {
      case None -> {
        match bv {
          case None -> ()
          case Some(_) -> return true
        }
      }
      case Some(x) -> {
        match bv {
          case None -> return false
          case Some(y) -> {
            val cmp = compareValues(x, y)
            if cmp != 0 {
              if s.descending {
                return cmp < 0
              }
              return cmp > 0
            }
          }
        }
      }
    }
  }
  return false
}

/// `docs` from offset `from`, at most `size`.
@stable(since = "0.1")
pub func window(docs: in List[FakeDoc], from: in Int, size: in Int): List[FakeDoc] {
  val acc: List[FakeDoc] = newList()
  var i = from
  while i < docs.count and acc.count < size {
    acc.add(docs[i])
    i = i + 1
  }
  return acc
}

// ─── JSON ────────────────────────────────────────────────────────────────────
/// The string form of a scalar JSON value (numbers and booleans as written).
@stable(since = "0.1")
pub func scalarText(v: in JsonElement): String {
  if isJsonString(v) {
    return getString(v)
  }
  return getRawText(v)
}

/// A JSON object of the string fields of `doc`, plus `"id"` when `withId`.
@stable(since = "0.1")
pub func docJson(doc: in FakeDoc, withId: in Bool): String {
  var body = "{"
  var first = true
  if withId {
    body = body + "\"id\":" + encodeString(doc.id)
    first = false
  }
  for e in mapEntries(doc.fields) {
    if not first {
      body = body + ","
    }
    body = body + encodeString(e.key) + ":" + encodeString(e.value)
    first = false
  }
  return body + "}"
}

/// The string fields of the JSON object `obj`, skipping `skipKey`.
@stable(since = "0.1")
pub func fieldsOf(obj: in JsonElement, skipKey: in String): Map[String, String] {
  val m: Map[String, String] = newMap()
  var en = enumerateObject(obj)
  while objectMoveNext(en) {
    val p = objectCurrent(en)
    val k = propertyName(p)
    if k != skipKey {
      m[k] = scalarText(propertyValue(p))
    }
  }
  return m
}

/// The integer property `name` of `obj`, or `fallback`.
@stable(since = "0.1")
pub func intProp(obj: in JsonElement, name: in String, fallback: in Int): Int {
  match tryGetProperty(obj, name) {
    case Some(v) -> {
      match tryGetInt(v) {
        case Some(n) -> return n
        case None -> return fallback
      }
    }
    case None -> return fallback
  }
}

/// The string property `name` of `obj`, or "".
@stable(since = "0.1")
pub func stringProp(obj: in JsonElement, name: in String): String {
  match tryGetProperty(obj, name) {
    case Some(v) -> return scalarText(v)
    case None -> return ""
  }
}

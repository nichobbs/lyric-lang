//! The Elasticsearch half of `Search.Fakes`: `fakeElasticsearch(engine, ctx)`
//! answers one request the way Elasticsearch 8 does for the operations
//! `lyric-search`'s backend sends (`elasticsearch_backend.l`).
//!
//! A write is visible to `_search` only after a refresh; `GET /{index}/_doc/{id}`
//! reads the live set.  A request this fake does not understand is a 400, so a
//! backend cannot pass by sending something the fake ignored.
@runtime_checked
@io
package Search.Fakes

import Std.Core
import Std.Collections
import Std.Json
import Std.String as Str
import Std.HttpServer

// What `_search` was asked for.  `problem` is set when the body used a clause
// this fake does not implement.
record EsSearch {
  from: Int
  size: Int
  hasText: Bool
  text: String
  filters: List[FakeFilter]
  sorts: List[FakeSort]
  hasPrefix: Bool
  prefixField: String
  prefixText: String
  problem: String
}

func pathSegments(path: in String): List[String] {
  val acc: List[String] = newList()
  for part in Str.split(path, "/") {
    if part.length > 0 {
      acc.add(part)
    }
  }
  return acc
}

func esError(ctx: in HttpContext, status: in Int, kind: in String, reason: in String): Unit {
  respondJson(
    ctx,
    status,
    "{\"error\":{\"type\":" + encodeString(kind) + ",\"reason\":" + encodeString(reason) + "},\"status\":" +
      status.toString() +
      "}"
  )
}

func refreshRequested(query: in String): Bool {
  return Str.contains(query, "refresh=true") or Str.contains(query, "refresh=wait_for") or query == "refresh"
}

func refresh(ix: in FakeIndex): Unit {
  ix.snapshot = copyDocs(ix.docs)
}

// Store `doc`, bump its version, and refresh when asked.  True when it was new.
func esStore(ix: in FakeIndex, doc: in FakeDoc, refreshNow: in Bool): Bool {
  var isNew = true
  match findDoc(ix.docs, doc.id) {
    case Some(_) -> {
      isNew = false
    }
    case None -> ()
  }
  ix.docs = withDoc(ix.docs, doc)
  val before = if ix.versions.containsKey(doc.id) { ix.versions[doc.id] } else { 0 }
  ix.versions[doc.id] = before + 1
  if refreshNow {
    refresh(ix)
  }
  return isNew
}

func esWriteBody(ix: in FakeIndex, id: in String, isNew: in Bool): String {
  val result = if isNew { "created" } else { "updated" }
  return "{\"_index\":" + encodeString(ix.name) + ",\"_id\":" + encodeString(id) + ",\"_version\":" +
    ix.versions[id].toString() +
    ",\"result\":\"" +
    result +
    "\"}"
}

// ─── Search body ─────────────────────────────────────────────────────────────
func esFilterOf(clause: in JsonElement, acc: in List[FakeFilter]): String {
  var en = enumerateObject(clause)
  if not objectMoveNext(en) {
    return "empty filter clause"
  }
  val kind = objectCurrent(en)
  val name = propertyName(kind)
  val body = propertyValue(kind)
  var inner = enumerateObject(body)
  if not objectMoveNext(inner) {
    return "empty " + name + " clause"
  }
  val fieldProp = objectCurrent(inner)
  val field = propertyName(fieldProp)
  val arg = propertyValue(fieldProp)
  if name == "term" {
    acc.add(FakeFilter(field = field, op = "eq", value = scalarText(arg)))
    return ""
  }
  if name == "match" {
    acc.add(FakeFilter(field = field, op = "contains", value = scalarText(arg)))
    return ""
  }
  if name == "range" {
    var bounds = enumerateObject(arg)
    while objectMoveNext(bounds) {
      val b = objectCurrent(bounds)
      val op = propertyName(b)
      if op == "gt" or op == "gte" or op == "lt" or op == "lte" {
        acc.add(FakeFilter(field = field, op = op, value = scalarText(propertyValue(b))))
      } else {
        return "unknown range bound " + op
      }
    }
    return ""
  }
  return "unknown filter clause " + name
}

func esParseSearch(body: in String): Result[EsSearch, String] {
  match tryParseJson(body) {
    case Err(msg) -> return Err("invalid JSON: " + msg)
    case Ok(doc) -> {
      defer {
        disposeJson(doc)
      }
      val root = rootElement(doc)
      val filters: List[FakeFilter] = newList()
      val sorts: List[FakeSort] = newList()
      var hasText = false
      var text = ""
      var hasPrefix = false
      var prefixField = ""
      var prefixText = ""
      var problem = ""
      match tryGetProperty(root, "query") {
        case None -> ()
        case Some(q) -> {
          match tryGetProperty(q, "bool") {
            case Some(b) -> {
              match tryGetProperty(b, "must") {
                case Some(arr) -> {
                  var en = enumerateArray(arr)
                  while arrayMoveNext(en) {
                    val clause = arrayCurrent(en)
                    match tryGetProperty(clause, "multi_match") {
                      case Some(mm) -> {
                        hasText = true
                        text = stringProp(mm, "query")
                      }
                      case None -> {
                        if not hasProperty(clause, "match_all") {
                          problem = "unknown must clause"
                        }
                      }
                    }
                  }
                }
                case None -> ()
              }
              match tryGetProperty(b, "filter") {
                case Some(arr) -> {
                  var en = enumerateArray(arr)
                  while arrayMoveNext(en) {
                    val why = esFilterOf(arrayCurrent(en), filters)
                    if why.length > 0 {
                      problem = why
                    }
                  }
                }
                case None -> ()
              }
            }
            case None -> {
              match tryGetProperty(q, "match_phrase_prefix") {
                case Some(mp) -> {
                  var en = enumerateObject(mp)
                  if objectMoveNext(en) {
                    val p = objectCurrent(en)
                    hasPrefix = true
                    prefixField = propertyName(p)
                    prefixText = scalarText(propertyValue(p))
                  }
                }
                case None -> {
                  if not hasProperty(q, "match_all") {
                    problem = "unknown query"
                  }
                }
              }
            }
          }
        }
      }
      match tryGetProperty(root, "sort") {
        case None -> ()
        case Some(arr) -> {
          var en = enumerateArray(arr)
          while arrayMoveNext(en) {
            var props = enumerateObject(arrayCurrent(en))
            if objectMoveNext(props) {
              val p = objectCurrent(props)
              sorts.add(FakeSort(field = propertyName(p), descending = stringProp(propertyValue(p), "order") == "desc"))
            }
          }
        }
      }
      return Ok(
        EsSearch(
          from = intProp(root, "from", 0),
          size = intProp(root, "size", 10),
          hasText = hasText,
          text = text,
          filters = filters,
          sorts = sorts,
          hasPrefix = hasPrefix,
          prefixField = prefixField,
          prefixText = prefixText,
          problem = problem
        )
      )
    }
  }
}

// `match_phrase_prefix`: the words of `phrase` appear next to each other in
// `value`, the last one as a prefix.
func phrasePrefixHolds(value: in String, phrase: in String): Bool {
  val have = words(value)
  val want = words(phrase)
  if want.count == 0 {
    return false
  }
  var start = 0
  while start + want.count <= have.count {
    var ok = true
    var k = 0
    while k < want.count {
      val h = have[start + k]
      if k == want.count - 1 {
        if not Str.startsWith(h, want[k]) {
          ok = false
        }
      } else {
        if h != want[k] {
          ok = false
        }
      }
      k = k + 1
    }
    if ok {
      return true
    }
    start = start + 1
  }
  return false
}

func esMatches(doc: in FakeDoc, s: in EsSearch): Bool {
  for f in s.filters.toArray() {
    if not filterHolds(doc, f, false) {
      return false
    }
  }
  if s.hasText {
    val have = docWords(doc)
    var any = false
    for w in words(s.text).toArray() {
      if stringListHas(have, w) {
        any = true
      }
    }
    if not any {
      return false
    }
  }
  if s.hasPrefix {
    match fieldOf(doc, s.prefixField) {
      case None -> return false
      case Some(v) -> {
        if not phrasePrefixHolds(v, s.prefixText) {
          return false
        }
      }
    }
  }
  return true
}

func esSearch(e: in FakeEngine, ctx: in HttpContext, indexName: in String): Unit {
  match findIndex(e, indexName) {
    case None -> esError(ctx, 404, "index_not_found_exception", "no such index [" + indexName + "]")
    case Some(ix) -> {
      match esParseSearch(requestBody(ctx)) {
        case Err(msg) -> esError(ctx, 400, "parsing_exception", msg)
        case Ok(s) -> {
          if s.problem.length > 0 {
            esError(ctx, 400, "parsing_exception", s.problem)
          } else if s.from < 0 or s.size < 0 or s.from + s.size > 10000 {
            esError(ctx, 400, "illegal_argument_exception", "Result window is too large")
          } else {
            val matched: List[FakeDoc] = newList()
            for d in ix.snapshot.toArray() {
              if esMatches(d, s) {
                matched.add(d)
              }
            }
            val page = window(sortDocs(matched, s.sorts), s.from, s.size)
            var hits = ""
            var first = true
            for d in page.toArray() {
              if not first {
                hits = hits + ","
              }
              first = false
              hits = hits + "{\"_index\":" + encodeString(ix.name) + ",\"_id\":" + encodeString(d.id) +
                ",\"_score\":1.0,\"_source\":" +
                docJson(d, false) +
                "}"
            }
            respondJson(
              ctx,
              200,
              "{\"took\":1,\"timed_out\":false,\"hits\":{\"total\":{\"value\":" + matched.count.toString() +
                ",\"relation\":\"eq\"},\"hits\":[" +
                hits +
                "]}}"
            )
          }
        }
      }
    }
  }
}

// ─── Bulk ────────────────────────────────────────────────────────────────────
func esBulk(e: in FakeEngine, ctx: in HttpContext): Unit {
  val refreshNow = refreshRequested(requestQuery(ctx))
  val lines: List[String] = newList()
  for line in Str.split(requestBody(ctx), "\n") {
    if Str.trim(line).length > 0 {
      lines.add(line)
    }
  }
  if lines.count % 2 != 0 {
    esError(ctx, 400, "illegal_argument_exception", "the bulk body must be pairs of action and source lines")
    return
  }
  var items = ""
  var first = true
  var i = 0
  while i < lines.count {
    match tryParseJson(lines[i]) {
      case Err(msg) -> {
        esError(ctx, 400, "illegal_argument_exception", "bad bulk action line: " + msg)
        return
      }
      case Ok(action) -> {
        val a = rootElement(action)
        match tryGetProperty(a, "index") {
          case None -> {
            disposeJson(action)
            esError(ctx, 400, "illegal_argument_exception", "only the index action is implemented")
            return
          }
          case Some(meta) -> {
            val indexName = stringProp(meta, "_index")
            val id = stringProp(meta, "_id")
            disposeJson(action)
            match tryParseJson(lines[i + 1]) {
              case Err(msg) -> {
                esError(ctx, 400, "illegal_argument_exception", "bad bulk source line: " + msg)
                return
              }
              case Ok(src) -> {
                val fields = fieldsOf(rootElement(src), "")
                disposeJson(src)
                val ix = indexOrCreate(e, indexName)
                val isNew = esStore(ix, FakeDoc(id = id, fields = fields), refreshNow)
                if not first {
                  items = items + ","
                }
                first = false
                items = items + "{\"index\":{\"_index\":" + encodeString(indexName) + ",\"_id\":" + encodeString(id) +
                  ",\"_version\":" +
                  ix.versions[id].toString() +
                  ",\"result\":\"" +
                  (if isNew { "created" } else { "updated" }) +
                  "\",\"status\":" +
                  (if isNew { "201" } else { "200" }) +
                  "}}"
              }
            }
          }
        }
      }
    }
    i = i + 2
  }
  respondJson(ctx, 200, "{\"took\":1,\"errors\":false,\"items\":[" + items + "]}")
}

// ─── Routes ──────────────────────────────────────────────────────────────────
func esNoIndex(ctx: in HttpContext, indexName: in String): Unit {
  esError(ctx, 404, "index_not_found_exception", "no such index [" + indexName + "]")
}

func esDocRoute(e: in FakeEngine, ctx: in HttpContext, method: in String, indexName: in String, id: in String): Unit {
  val query = requestQuery(ctx)
  if method == "PUT" {
    match tryParseJson(requestBody(ctx)) {
      case Err(msg) -> esError(ctx, 400, "parse_exception", msg)
      case Ok(src) -> {
        val fields = fieldsOf(rootElement(src), "")
        disposeJson(src)
        val ix = indexOrCreate(e, indexName)
        val isNew = esStore(ix, FakeDoc(id = id, fields = fields), refreshRequested(query))
        respondJson(ctx, if isNew { 201 } else { 200 }, esWriteBody(ix, id, isNew))
      }
    }
    return
  }
  match findIndex(e, indexName) {
    case None -> esNoIndex(ctx, indexName)
    case Some(ix) -> {
      match findDoc(ix.docs, id) {
        case None -> {
          if method == "GET" {
            respondJson(ctx, 404, "{\"_index\":" + encodeString(indexName) + ",\"_id\":" + encodeString(id) + ",\"found\":false}")
          } else {
            respondJson(ctx, 404, "{\"_id\":" + encodeString(id) + ",\"result\":\"not_found\"}")
          }
        }
        case Some(d) -> {
          if method == "GET" {
            respondJson(
              ctx,
              200,
              "{\"_index\":" + encodeString(indexName) + ",\"_id\":" + encodeString(id) + ",\"found\":true,\"_source\":" +
                docJson(d, false) +
                "}"
            )
          } else {
            ix.docs = withoutDoc(ix.docs, id)
            if refreshRequested(query) {
              refresh(ix)
            }
            respondJson(ctx, 200, "{\"_id\":" + encodeString(id) + ",\"result\":\"deleted\"}")
          }
        }
      }
    }
  }
}

/// Answer one Elasticsearch request against `e`.
@stable(since = "0.1")
pub func fakeElasticsearch(e: in FakeEngine, ctx: in HttpContext): Unit {
  e.requests = e.requests + 1
  val method = requestMethod(ctx)
  val segs = pathSegments(requestPath(ctx))
  if segs.count == 0 {
    if method == "GET" {
      respondJson(
        ctx,
        200,
        "{\"name\":\"fake-es\",\"version\":{\"number\":\"8.14.0\"},\"tagline\":\"You Know, for Search\"}"
      )
    } else {
      esError(ctx, 405, "method_not_allowed", method + " /")
    }
    return
  }
  if segs.count == 1 and segs[0] == "_bulk" and method == "POST" {
    esBulk(e, ctx)
    return
  }
  val indexName = segs[0]
  if segs.count == 1 and method == "PUT" {
    match findIndex(e, indexName) {
      case Some(_) -> esError(ctx, 400, "resource_already_exists_exception", "index [" + indexName + "] already exists")
      case None -> {
        val _ = createIndex(e, indexName)
        respondJson(
          ctx,
          200,
          "{\"acknowledged\":true,\"shards_acknowledged\":true,\"index\":" + encodeString(indexName) + "}"
        )
      }
    }
    return
  }
  if segs.count == 1 and method == "DELETE" {
    match findIndex(e, indexName) {
      case None -> esNoIndex(ctx, indexName)
      case Some(_) -> {
        dropIndex(e, indexName)
        respondJson(ctx, 200, "{\"acknowledged\":true}")
      }
    }
    return
  }
  if segs.count == 2 and segs[1] == "_search" and method == "POST" {
    esSearch(e, ctx, indexName)
    return
  }
  if segs.count == 2 and segs[1] == "_refresh" and method == "POST" {
    match findIndex(e, indexName) {
      case None -> esNoIndex(ctx, indexName)
      case Some(ix) -> {
        refresh(ix)
        respondJson(ctx, 200, "{\"_shards\":{\"total\":1,\"successful\":1,\"failed\":0}}")
      }
    }
    return
  }
  if segs.count == 3 and segs[1] == "_doc" and (method == "PUT" or method == "GET" or method == "DELETE") {
    esDocRoute(e, ctx, method, indexName, segs[2])
    return
  }
  esError(ctx, 400, "no_handler_found_exception", "no route for " + method + " " + requestPath(ctx))
}

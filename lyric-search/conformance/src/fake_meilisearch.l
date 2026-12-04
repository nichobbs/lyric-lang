//! The Meilisearch half of `Search.Fakes`: `fakeMeilisearch(engine, ctx)`
//! answers one request the way Meilisearch 1.x does for the operations
//! `lyric-search`'s backend sends (`meilisearch_backend.l`).
//!
//! Every write is an asynchronous task: the response is `202` with a `taskUid`,
//! and the task is applied, in order, when `GET /tasks/{uid}` asks for it, which
//! is what the backend polls.  A search may filter only on attributes the index
//! declared in `filterableAttributes` and sort on `sortableAttributes`, as the
//! real engine requires.  A request this fake does not understand is a 400.
@runtime_checked
@io
package Search.Fakes

import Std.Core
import Std.Collections
import Std.Json
import Std.String as Str
import Std.HttpServer
import Std.Parse

// What `/search` was asked for.
record MsSearch {
  q: String
  offset: Int
  limit: Int
  filters: List[FakeFilter]
  sorts: List[FakeSort]
  showScore: Bool
  problem: String
}

func msError(ctx: in HttpContext, status: in Int, code: in String, message: in String): Unit {
  respondJson(
    ctx,
    status,
    "{\"message\":" + encodeString(message) + ",\"code\":" + encodeString(code) +
      ",\"type\":\"invalid_request\",\"link\":\"\"}"
  )
}

func msNoIndex(ctx: in HttpContext, indexName: in String): Unit {
  msError(ctx, 404, "index_not_found", "Index `" + indexName + "` not found.")
}

// ─── Tasks ───────────────────────────────────────────────────────────────────
func msEnqueue(e: in FakeEngine, kind: in String, indexName: in String, body: in String, docId: in String): FakeTask {
  val t = FakeTask(
    uid = e.nextTask,
    kind = kind,
    index = indexName,
    body = body,
    docId = docId,
    status = "enqueued",
    error = ""
  )
  e.nextTask = e.nextTask + 1
  e.tasks.add(t)
  return t
}

func msTaskType(kind: in String): String {
  if kind == "create" {
    return "indexCreation"
  }
  if kind == "settings" {
    return "settingsUpdate"
  }
  if kind == "add" {
    return "documentAdditionOrUpdate"
  }
  if kind == "delete-doc" {
    return "documentDeletion"
  }
  return "indexDeletion"
}

func msAccepted(ctx: in HttpContext, t: in FakeTask): Unit {
  respondJson(
    ctx,
    202,
    "{\"taskUid\":" + t.uid.toString() + ",\"indexUid\":" + encodeString(t.index) +
      ",\"status\":\"enqueued\",\"type\":\"" +
      msTaskType(t.kind) +
      "\",\"enqueuedAt\":\"2026-01-01T00:00:00Z\"}"
  )
}

func msStringList(arr: in JsonElement): List[String] {
  val acc: List[String] = newList()
  var en = enumerateArray(arr)
  while arrayMoveNext(en) {
    acc.add(scalarText(arrayCurrent(en)))
  }
  return acc
}

func msFail(t: in FakeTask, message: in String): Unit {
  t.status = "failed"
  t.error = message
}

func msApply(e: in FakeEngine, t: in FakeTask): Unit {
  if t.kind == "create" {
    match findIndex(e, t.index) {
      case Some(_) -> msFail(t, "Index `" + t.index + "` already exists.")
      case None -> {
        val _ = createIndex(e, t.index)
        t.status = "succeeded"
      }
    }
    return
  }
  if t.kind == "delete-index" {
    match findIndex(e, t.index) {
      case None -> msFail(t, "Index `" + t.index + "` not found.")
      case Some(_) -> {
        dropIndex(e, t.index)
        t.status = "succeeded"
      }
    }
    return
  }
  if t.kind == "add" {
    val ix = indexOrCreate(e, t.index)
    match tryParseJson(t.body) {
      case Err(msg) -> msFail(t, "Invalid JSON: " + msg)
      case Ok(doc) -> {
        var failed = ""
        var en = enumerateArray(rootElement(doc))
        while arrayMoveNext(en) {
          val obj = arrayCurrent(en)
          val id = stringProp(obj, "id")
          if id.length == 0 {
            failed = "A document is missing the primary key `id`."
          } else {
            ix.docs = withDoc(ix.docs, FakeDoc(id = id, fields = fieldsOf(obj, "id")))
          }
        }
        disposeJson(doc)
        ix.snapshot = copyDocs(ix.docs)
        if failed.length > 0 {
          msFail(t, failed)
        } else {
          t.status = "succeeded"
        }
      }
    }
    return
  }
  match findIndex(e, t.index) {
    case None -> msFail(t, "Index `" + t.index + "` not found.")
    case Some(ix) -> {
      if t.kind == "delete-doc" {
        ix.docs = withoutDoc(ix.docs, t.docId)
        ix.snapshot = copyDocs(ix.docs)
        t.status = "succeeded"
      } else {
        match tryParseJson(t.body) {
          case Err(msg) -> msFail(t, "Invalid JSON: " + msg)
          case Ok(doc) -> {
            val root = rootElement(doc)
            match tryGetProperty(root, "filterableAttributes") {
              case Some(arr) -> {
                ix.filterable = msStringList(arr)
              }
              case None -> ()
            }
            match tryGetProperty(root, "sortableAttributes") {
              case Some(arr) -> {
                ix.sortable = msStringList(arr)
              }
              case None -> ()
            }
            disposeJson(doc)
            t.status = "succeeded"
          }
        }
      }
    }
  }
}

// Apply every task up to and including `uid`, in order, then describe it.
func msTaskRoute(e: in FakeEngine, ctx: in HttpContext, uid: in Int): Unit {
  var found = false
  for t in e.tasks.toArray() {
    if t.uid <= uid and t.status == "enqueued" {
      msApply(e, t)
    }
    if t.uid == uid {
      found = true
      var errorPart = ""
      if t.status == "failed" {
        errorPart = ",\"error\":{\"message\":" + encodeString(t.error) + ",\"code\":\"task_failed\"}"
      }
      respondJson(
        ctx,
        200,
        "{\"uid\":" + t.uid.toString() + ",\"indexUid\":" + encodeString(t.index) + ",\"status\":\"" + t.status +
          "\",\"type\":\"" +
          msTaskType(t.kind) +
          "\"" +
          errorPart +
          "}"
      )
    }
  }
  if not found {
    msError(ctx, 404, "task_not_found", "Task `" + uid.toString() + "` not found.")
  }
}

// ─── Search ──────────────────────────────────────────────────────────────────
// A filter expression: `field OP 'value'` clauses joined by AND, with the
// value in single quotes and `\` escaping, as `msBuildFilter` writes it.
// Returns "" or the reason it was not understood.
func msParseFilter(expr: in String, acc: in List[FakeFilter]): String {
  var p = 0
  val n = expr.length
  while p < n {
    while p < n and expr.substring(p, 1) == " " {
      p = p + 1
    }
    var field = ""
    while p < n and expr.substring(p, 1) != " " {
      field = field + expr.substring(p, 1)
      p = p + 1
    }
    while p < n and expr.substring(p, 1) == " " {
      p = p + 1
    }
    var op = ""
    if p + 8 <= n and expr.substring(p, 8) == "CONTAINS" {
      op = "contains"
      p = p + 8
    } else if p + 2 <= n and expr.substring(p, 2) == ">=" {
      op = "gte"
      p = p + 2
    } else if p + 2 <= n and expr.substring(p, 2) == "<=" {
      op = "lte"
      p = p + 2
    } else if p < n and expr.substring(p, 1) == ">" {
      op = "gt"
      p = p + 1
    } else if p < n and expr.substring(p, 1) == "<" {
      op = "lt"
      p = p + 1
    } else if p < n and expr.substring(p, 1) == "=" {
      op = "eq"
      p = p + 1
    } else {
      return "unknown operator in filter"
    }
    while p < n and expr.substring(p, 1) == " " {
      p = p + 1
    }
    if p >= n or expr.substring(p, 1) != "'" {
      return "filter value must be quoted"
    }
    p = p + 1
    var value = ""
    var closed = false
    while p < n and not closed {
      val c = expr.substring(p, 1)
      if c == "\\" and p + 1 < n {
        value = value + expr.substring(p + 1, 1)
        p = p + 2
      } else if c == "'" {
        closed = true
        p = p + 1
      } else {
        value = value + c
        p = p + 1
      }
    }
    if not closed {
      return "unterminated filter value"
    }
    acc.add(FakeFilter(field = field, op = op, value = value))
    while p < n and expr.substring(p, 1) == " " {
      p = p + 1
    }
    if p < n {
      if p + 3 <= n and expr.substring(p, 3) == "AND" {
        p = p + 3
      } else {
        return "expected AND between filter clauses"
      }
    }
  }
  return ""
}

func msParseSearch(body: in String): Result[MsSearch, String] {
  match tryParseJson(body) {
    case Err(msg) -> return Err("invalid JSON: " + msg)
    case Ok(doc) -> {
      defer {
        disposeJson(doc)
      }
      val root = rootElement(doc)
      val filters: List[FakeFilter] = newList()
      val sorts: List[FakeSort] = newList()
      var problem = ""
      val filterText = stringProp(root, "filter")
      if filterText.length > 0 {
        problem = msParseFilter(filterText, filters)
      }
      match tryGetProperty(root, "sort") {
        case None -> ()
        case Some(arr) -> {
          for spec in msStringList(arr).toArray() {
            val parts = Str.split(spec, ":")
            if parts.length != 2 or (parts[1] != "asc" and parts[1] != "desc") {
              problem = "bad sort " + spec
            } else {
              sorts.add(FakeSort(field = parts[0], descending = parts[1] == "desc"))
            }
          }
        }
      }
      var showScore = false
      match tryGetProperty(root, "showRankingScore") {
        case Some(v) -> {
          showScore = getRawText(v) == "true"
        }
        case None -> ()
      }
      return Ok(
        MsSearch(
          q = stringProp(root, "q"),
          offset = intProp(root, "offset", 0),
          limit = intProp(root, "limit", 20),
          filters = filters,
          sorts = sorts,
          showScore = showScore,
          problem = problem
        )
      )
    }
  }
}

// Every word of the query must match a word of the document, and the last
// one may be a prefix: Meilisearch's default.
func msTextHolds(doc: in FakeDoc, q: in String): Bool {
  val want = words(q)
  if want.count == 0 {
    return true
  }
  val have = docWords(doc)
  var i = 0
  while i < want.count {
    var hit = false
    for h in have.toArray() {
      if i == want.count - 1 {
        if Str.startsWith(h, want[i]) {
          hit = true
        }
      } else {
        if h == want[i] {
          hit = true
        }
      }
    }
    if not hit {
      return false
    }
    i = i + 1
  }
  return true
}

func msSearch(e: in FakeEngine, ctx: in HttpContext, indexName: in String): Unit {
  match findIndex(e, indexName) {
    case None -> msNoIndex(ctx, indexName)
    case Some(ix) -> {
      match msParseSearch(requestBody(ctx)) {
        case Err(msg) -> msError(ctx, 400, "bad_request", msg)
        case Ok(s) -> {
          var refused = s.problem
          var refusedCode = "invalid_search_filter"
          for f in s.filters.toArray() {
            if not stringListHas(ix.filterable, f.field) {
              refused = "Attribute `" + f.field + "` is not filterable. This index has no filterable attributes set for it."
              refusedCode = "invalid_search_filter"
            }
          }
          for so in s.sorts.toArray() {
            if not stringListHas(ix.sortable, so.field) {
              refused = "Attribute `" + so.field + "` is not sortable."
              refusedCode = "invalid_search_sort"
            }
          }
          if refused.length > 0 {
            msError(ctx, 400, refusedCode, refused)
          } else if s.offset < 0 or s.limit < 0 {
            msError(ctx, 400, "invalid_search_limit", "offset and limit must not be negative")
          } else {
            val matched: List[FakeDoc] = newList()
            for d in ix.snapshot.toArray() {
              var ok = msTextHolds(d, s.q)
              for f in s.filters.toArray() {
                if not filterHolds(d, f, true) {
                  ok = false
                }
              }
              if ok {
                matched.add(d)
              }
            }
            val page = window(sortDocs(matched, s.sorts), s.offset, s.limit)
            var hits = ""
            var first = true
            for d in page.toArray() {
              if not first {
                hits = hits + ","
              }
              first = false
              var hit = docJson(d, true)
              if s.showScore {
                hit = hit.substring(0, hit.length - 1) + ",\"_rankingScore\":1.0}"
              }
              hits = hits + hit
            }
            respondJson(
              ctx,
              200,
              "{\"hits\":[" + hits + "],\"query\":" + encodeString(s.q) + ",\"processingTimeMs\":1,\"limit\":" +
                s.limit.toString() +
                ",\"offset\":" +
                s.offset.toString() +
                ",\"estimatedTotalHits\":" +
                matched.count.toString() +
                "}"
            )
          }
        }
      }
    }
  }
}

// ─── Routes ──────────────────────────────────────────────────────────────────
/// Answer one Meilisearch request against `e`.
@stable(since = "0.1")
pub func fakeMeilisearch(e: in FakeEngine, ctx: in HttpContext): Unit {
  e.requests = e.requests + 1
  val method = requestMethod(ctx)
  val segs = pathSegments(requestPath(ctx))
  if segs.count == 1 and segs[0] == "health" and method == "GET" {
    respondJson(ctx, 200, "{\"status\":\"available\"}")
    return
  }
  if segs.count == 2 and segs[0] == "tasks" and method == "GET" {
    match parseOptInt(segs[1]) {
      case Some(uid) -> msTaskRoute(e, ctx, uid)
      case None -> msError(ctx, 400, "invalid_task_uids", "bad task uid")
    }
    return
  }
  if segs.count == 1 and segs[0] == "indexes" and method == "POST" {
    match tryParseJson(requestBody(ctx)) {
      case Err(msg) -> msError(ctx, 400, "bad_request", msg)
      case Ok(doc) -> {
        val uid = stringProp(rootElement(doc), "uid")
        disposeJson(doc)
        msAccepted(ctx, msEnqueue(e, "create", uid, "", ""))
      }
    }
    return
  }
  if segs.count >= 2 and segs[0] == "indexes" {
    val indexName = segs[1]
    if segs.count == 2 and method == "DELETE" {
      msAccepted(ctx, msEnqueue(e, "delete-index", indexName, "", ""))
      return
    }
    if segs.count == 3 and segs[2] == "settings" and method == "PATCH" {
      msAccepted(ctx, msEnqueue(e, "settings", indexName, requestBody(ctx), ""))
      return
    }
    if segs.count == 3 and segs[2] == "documents" and method == "POST" {
      msAccepted(ctx, msEnqueue(e, "add", indexName, requestBody(ctx), ""))
      return
    }
    if segs.count == 3 and segs[2] == "search" and method == "POST" {
      msSearch(e, ctx, indexName)
      return
    }
    if segs.count == 4 and segs[2] == "documents" and method == "DELETE" {
      msAccepted(ctx, msEnqueue(e, "delete-doc", indexName, "", segs[3]))
      return
    }
    if segs.count == 4 and segs[2] == "documents" and method == "GET" {
      match findIndex(e, indexName) {
        case None -> msNoIndex(ctx, indexName)
        case Some(ix) -> {
          match findDoc(ix.docs, segs[3]) {
            case None -> msError(ctx, 404, "document_not_found", "Document `" + segs[3] + "` not found.")
            case Some(d) -> respondJson(ctx, 200, docJson(d, true))
          }
        }
      }
      return
    }
  }
  msError(ctx, 400, "no_route", "no route for " + method + " " + requestPath(ctx))
}

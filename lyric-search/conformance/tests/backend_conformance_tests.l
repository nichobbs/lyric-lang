//! tests/backend_conformance_tests.l — `Testing.Conformance.Search` against the
//! Elasticsearch or the Meilisearch backend of lyric-search (whichever feature
//! is active), over HTTP, against the stateful fake in `src/`.
//!
//! The fake runs on its own thread: a `Task.Run` worker on `--target dotnet`
//! (`spawn` is synchronous there), a `spawn` inside a `scope` on `--target
//! jvm`.  The scenario returns the suite's failures as text and asks the fake to
//! stop before any assertion runs, so a failed case never leaves the server
//! blocked.  Each case of the suite gets a fresh backend: the factory asks the fake
//! to empty its state and connects a new client.
@test_module
package Search.Conformance.BackendTests

import Std.Core
import Std.Collections
import Std.Testing
import Std.String
import Std.Http
import Std.HttpServer
import Search
import Search.Fakes
import Testing.Conformance
import Testing.Conformance.Search as SearchConformance

val stopPath: String = "/__stop"

val resetPath: String = "/__reset"

// The fake's state lives inside the server task: a `spawn` may not share a
// record with identity with its spawner (T0225), so the client empties it with
// a request instead of reaching in.
func serveUntilStopped(l: in HttpListener): Unit {
  val e = newFakeEngine()
  var running = true
  while running {
    val ctx = nextContext(l)
    if requestPath(ctx) == stopPath {
      respondText(ctx, 200, "stopped")
      running = false
    } else if requestPath(ctx) == resetPath {
      resetEngine(e)
      respondText(ctx, 200, "reset")
    } else {
      dispatch(e, ctx)
    }
  }
}

@cfg(feature = "elasticsearch")
func dispatch(e: in FakeEngine, ctx: in HttpContext): Unit {
  fakeElasticsearch(e, ctx)
}

@cfg(feature = "meilisearch")
func dispatch(e: in FakeEngine, ctx: in HttpContext): Unit {
  fakeMeilisearch(e, ctx)
}

@cfg(target = "dotnet")
extern type Task = "System.Threading.Tasks.Task"

@cfg(target = "dotnet")
@externStatic
@externTarget("System.Threading.Tasks.Task.Run")
func taskRun(work: in () -> Unit): Task = ()

@cfg(target = "dotnet")
@externInstance
@externTarget("System.Threading.Tasks.Task.Wait")
func taskWait(t: in Task): Unit = ()

@cfg(target = "dotnet")
func withFake(port: in Int, scenario: in (String) -> String): String {
  val l = startListener("http://127.0.0.1:" + port.toString() + "/")
  val server = taskRun({ -> serveUntilStopped(l) })
  val outcome = scenario("http://127.0.0.1:" + port.toString())
  taskWait(server)
  stopListener(l)
  outcome
}

@cfg(target = "jvm")
func withFake(port: in Int, scenario: in (String) -> String): String {
  val l = startListener("http://127.0.0.1:" + port.toString() + "/")
  var outcome = ""
  scope {
    val server = spawn serveUntilStopped(l)
    outcome = scenario("http://127.0.0.1:" + port.toString())
    await server
  }
  stopListener(l)
  outcome
}

func stopFake(baseUrl: in String): Unit {
  val _ = await defaultClient().get(baseUrl + stopPath)
}

// ─── The engine-specific index declarations ──────────────────────────────────
// The suite creates its index with an empty mapping.  Each engine is told what
// the suite filters and sorts on through the `mappingJson` argument of
// `createIndex`, which is the documented seam for it.
@cfg(feature = "elasticsearch")
val suiteMapping: String = "{\"mappings\":{\"properties\":{\"color\":{\"type\":\"keyword\"},\"kind\":{\"type\":\"keyword\"}}}}"

@cfg(feature = "meilisearch")
val suiteMapping: String = "{\"filterableAttributes\":[\"color\",\"kind\"],\"sortableAttributes\":[\"color\"]}"

// A SearchClient that gives `createIndex` the suite's mapping when the caller
// passes none and otherwise forwards every call unchanged.
ref record MappedClient {
  inner: SearchClient
}

impl SearchClient for MappedClient {
  async func index(doc: in SearchDocument): Result[IndexResult, SearchError]
    requires: doc.index.length > 0
  {
    return await self.inner.index(doc)
  }
  async func indexBatch(docs: in slice[SearchDocument]): Result[slice[IndexResult], SearchError] {
    return await self.inner.indexBatch(docs)
  }
  async func search(query: in SearchQuery): Result[SearchResult, SearchError]
    requires: query.index.length > 0
  {
    return await self.inner.search(query)
  }
  async func suggest(
    index: in String, text: in String, field: in String, size: in Int
  ): Result[SuggestResult, SearchError]
    requires: index.length > 0
    requires: field.length > 0
  {
    return await self.inner.suggest(index, text, field, size)
  }
  async func delete(index: in String, id: in String): Result[Unit, SearchError]
    requires: index.length > 0
  {
    return await self.inner.delete(index, id)
  }
  async func deleteIndex(index: in String): Result[Unit, SearchError]
    requires: index.length > 0
  {
    return await self.inner.deleteIndex(index)
  }
  async func exists(index: in String, id: in String): Result[Bool, SearchError]
    requires: index.length > 0
  {
    return await self.inner.exists(index, id)
  }
  async func createIndex(index: in String, mappingJson: in String): Result[Unit, SearchError]
    requires: index.length > 0
  {
    val mapping = if mappingJson.length == 0 { suiteMapping } else { mappingJson }
    return await self.inner.createIndex(index, mapping)
  }
}

@cfg(feature = "elasticsearch")
async func connectBackend(baseUrl: in String): Result[SearchClient, SearchError] {
  return await connectElasticsearch(baseUrl, "", "", "", 3000, 5000)
}

@cfg(feature = "meilisearch")
async func connectBackend(baseUrl: in String): Result[SearchClient, SearchError] {
  return await connectMeilisearch(baseUrl, "", 3000)
}

func resetFake(baseUrl: in String): Unit {
  val _ = await getAsync(baseUrl + resetPath)
}

func freshClient(baseUrl: in String): SearchClient {
  resetFake(baseUrl)
  match await connectBackend(baseUrl) {
    case Ok(inner) -> {
      val c: SearchClient = MappedClient(inner = inner)
      return c
    }
    case Err(err) -> {
      panic("could not connect to the fake: " + err.code + " " + err.message)
    }
  }
}

func conformanceScenario(baseUrl: in String): String {
  val checks = await SearchConformance.run({ -> freshClient(baseUrl) })
  stopFake(baseUrl)
  if failures(checks).length == 0 and caseCount(checks) > 0 {
    return ""
  }
  return summary(checks)
}

@cfg(feature = "elasticsearch")
test "the Elasticsearch backend conforms to SearchClient" {
  val outcome = withFake(19701, { url -> conformanceScenario(url) })
  assertEqual(outcome, "", "conformance failures")
}

@cfg(feature = "meilisearch")
test "the Meilisearch backend conforms to SearchClient" {
  val outcome = withFake(19702, { url -> conformanceScenario(url) })
  assertEqual(outcome, "", "conformance failures")
}

// ─── The fakes can fail the suite ────────────────────────────────────────────
// A fake that cannot say no proves nothing, so each one is shown to refuse what
// its engine refuses.
func postText(url: in String, body: in String): String {
  match await postAsync(url, body) {
    case Err(_) -> return "(transport error)"
    case Ok(response) -> {
      match await HttpResponse.bodyText(response) {
        case Ok(text) -> return text
        case Err(_) -> return "(no body)"
      }
    }
  }
}

func hasText(haystack: in String, needle: in String): Bool {
  return contains(haystack, needle)
}

@cfg(feature = "elasticsearch")
func refreshScenario(baseUrl: in String): String {
  val bulk = "{\"index\":{\"_index\":\"products\",\"_id\":\"p1\"}}\n{\"name\":\"widget\"}\n"
  val _ = postText(baseUrl + "/_bulk", bulk)
  val before = postText(baseUrl + "/products/_search", "{\"query\":{\"match_all\":{}}}")
  val _ = postText(baseUrl + "/products/_refresh", "")
  val after = postText(baseUrl + "/products/_search", "{\"query\":{\"match_all\":{}}}")
  stopFake(baseUrl)
  var seen = ""
  if hasText(before, "\"value\":0") {
    seen = seen + "invisible-before;"
  }
  if hasText(after, "\"value\":1") {
    seen = seen + "visible-after;"
  }
  return seen
}

@cfg(feature = "elasticsearch")
test "the Elasticsearch fake keeps a write invisible to search until a refresh" {
  assertEqual(
    withFake(19703, { url -> refreshScenario(url) }),
    "invisible-before;visible-after;",
    "search sees a bulk write only after _refresh"
  )
}

// The suite with no index declarations: Meilisearch refuses to filter or sort
// on attributes it was not told about.
@cfg(feature = "meilisearch")
func unmappedClient(baseUrl: in String): SearchClient {
  resetFake(baseUrl)
  match await connectBackend(baseUrl) {
    case Ok(inner) -> return inner
    case Err(err) -> {
      panic("could not connect to the fake: " + err.code + " " + err.message)
    }
  }
}

@cfg(feature = "meilisearch")
func unmappedScenario(baseUrl: in String): String {
  val checks = await SearchConformance.run({ -> unmappedClient(baseUrl) })
  stopFake(baseUrl)
  return summary(checks)
}

@cfg(feature = "meilisearch")
test "the Meilisearch fake refuses a filter or sort on an attribute the index did not declare" {
  val outcome = withFake(19704, { url -> unmappedScenario(url) })
  assertTrue(
    hasText(outcome, "an eq filter narrows the hits: search failed: SEARCH_FAILED HTTP 400"),
    "an undeclared filter attribute is a 400: " + outcome
  )
  assertTrue(
    hasText(outcome, "sort orders the hits: search failed: SEARCH_FAILED HTTP 400"),
    "an undeclared sort attribute is a 400: " + outcome
  )
}

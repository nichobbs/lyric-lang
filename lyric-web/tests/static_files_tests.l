//! tests/static_files_tests.l — static-file serving on every target and host,
//! Windows included (#8584): direct hits, mounts, traversal, and directory
//! links into and out of the root.  A directory link is an NTFS junction on
//! Windows (no symlink privilege needed) and a symlink elsewhere.  File
//! symlinks and link chains are covered by `dispatch_tests.l`, which runs on
//! POSIX hosts.
@test_module
package Web.StaticFilesTests

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Environment
import Std.File
import Std.Process
import Std.Testing
import Web

func decodeUtf8(bytes: in slice[Byte]): String {
  match tryDecodeUtf8(bytes) {
    case Some(s) -> s
    case None -> panic("decodeUtf8: fixture bytes were not valid UTF-8")
  }
}

func emptyParams(): Map[String, String] {
  val m: Map[String, String] = newMap()
  m
}

func getRequest(path: in String): Web.Request {
  Web.Request(
    method = "GET",
    path = path,
    pathParams = emptyParams(),
    queryParams = emptyParams(),
    headers = emptyParams(),
    body = ""
  )
}

record TextHandler {
  status: Int
  body: String
}

impl Web.Handler for TextHandler {
  func handle(req: in Web.Request): Web.Response {
    Web.text(self.status, self.body)
  }
}

func scratchDir(label: in String): String {
  val base = Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", "/tmp"))
  base + "/lyric_web_static_tests_" + label
}

func windowsPath(path: in String): String {
  path.replace("/", "\\")
}

// `rmdir /S` removes a junction without following it, which `rm -rf` under Git
// Bash does not promise.
func removeTree(dir: in String): Unit {
  if Environment.isWindows() {
    val _ = Process.run("cmd", ["/c", "rmdir", "/S", "/Q", windowsPath(dir)])
  } else {
    val _ = Process.run("rm", ["-rf", dir])
  }
}

func linkDirectory(target: in String, link: in String): Unit {
  val run = if Environment.isWindows() {
    Process.run("cmd", ["/c", "mklink", "/J", windowsPath(link), windowsPath(target)])
  } else {
    Process.run("ln", ["-s", target, link])
  }
  match run {
    case Ok(code) -> assertEqualInt(code, 0, "the directory link is created")
    case Err(_) -> panic("linkDirectory: could not run the link command for " + link)
  }
}

func serving(root: in String): Web.Router {
  Web.withStaticFiles(
    Web.create(),
    Web.StaticFiles(root = root, mountPrefix = "", cacheControlSeconds = 60, fallbackToIndex = false)
  )
}

test "static files: serves an existing file" {
  val dir = scratchDir("static_basic")
  val _ = createDir(dir)
  val _ = writeText(dir + "/hello.txt", "static hello")

  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(root = dir, mountPrefix = "", cacheControlSeconds = 60, fallbackToIndex = false)
  )
  router = Web.addGet(router, "/api-only", TextHandler(status = 200, body = "api"))

  val resp = Web.dispatch(router, getRequest("/hello.txt"))
  assertEqualInt(resp.status, 200, "existing static file is served")
  assertEqual(decodeUtf8(resp.bodyBytes), "static hello", "file content is served verbatim")
  assertEqual(resp.contentType, "text/plain; charset=utf-8", "content type is inferred from the extension")
}

test "static files: falls through to routes when no file matches" {
  val dir = scratchDir("static_fallthrough")
  val _ = createDir(dir)

  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(root = dir, mountPrefix = "", cacheControlSeconds = 60, fallbackToIndex = false)
  )
  router = Web.addGet(router, "/api-only", TextHandler(status = 200, body = "api"))

  val resp = Web.dispatch(router, getRequest("/api-only"))
  assertEqualInt(resp.status, 200, "no matching file: falls through to the route")
  assertEqual(decodeUtf8(resp.bodyBytes), "api", "route handler ran")
}

test "static files: respects a mount prefix" {
  val dir = scratchDir("static_mount")
  val _ = createDir(dir)
  val _ = writeText(dir + "/app.css", "body{color:red}")

  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(root = dir, mountPrefix = "/assets", cacheControlSeconds = 60, fallbackToIndex = false)
  )

  val hit = Web.dispatch(router, getRequest("/assets/app.css"))
  assertEqualInt(hit.status, 200, "file under the mount prefix is served")
  assertEqual(hit.contentType, "text/css; charset=utf-8", "css content type inferred")

  val miss = Web.dispatch(router, getRequest("/app.css"))
  assertEqualInt(miss.status, 404, "the same file outside the mount prefix is not served")
}

test "static files: rejects path traversal outside root" {
  val dir = scratchDir("static_traversal")
  val _ = createDir(dir + "/public")
  val _ = writeText(dir + "/secret.txt", "top secret")
  val _ = writeText(dir + "/public/ok.txt", "fine to serve")

  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(
      root = dir + "/public",
      mountPrefix = "",
      cacheControlSeconds = 60,
      fallbackToIndex = false
    )
  )

  val traversal = Web.dispatch(router, getRequest("/../secret.txt"))
  assertEqualInt(traversal.status, 404, "a traversal attempt never reaches the file outside root")

  val legit = Web.dispatch(router, getRequest("/ok.txt"))
  assertEqualInt(legit.status, 200, "a legitimate file inside root is still served")
  assertEqual(decodeUtf8(legit.bodyBytes), "fine to serve", "the in-root file content is correct")
}

test "static files: fallbackToIndex serves index.html for an unmatched static path" {
  val dir = scratchDir("static_fallback_index")
  val _ = createDir(dir)
  val _ = writeText(dir + "/index.html", "<h1>home</h1>")

  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(root = dir, mountPrefix = "", cacheControlSeconds = 60, fallbackToIndex = true)
  )

  val resp = Web.dispatch(router, getRequest("/some/spa/route"))
  assertEqualInt(resp.status, 200, "SPA fallback serves index.html")
  assertEqual(decodeUtf8(resp.bodyBytes), "<h1>home</h1>", "index.html content served")
}

test "static files: a mount matches whole path segments only" {
  val dir = scratchDir("mount_boundary")
  val _ = createDir(dir)
  val _ = writeText(dir + "/a.txt", "file-a")
  var router = Web.create()
  router = Web.addGet(router, "/assetsX/a.txt", TextHandler(status = 200, body = "route"))
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(root = dir, mountPrefix = "/assets", cacheControlSeconds = 60, fallbackToIndex = false)
  )
  assertEqual(decodeUtf8(Web.dispatch(router, getRequest("/assets/a.txt")).bodyBytes), "file-a", "inside the mount")
  assertEqual(
    decodeUtf8(Web.dispatch(router, getRequest("/assetsX/a.txt")).bodyBytes),
    "route",
    "a sibling path is not the mount"
  )
}

test "static files: answers 404 for a backslash traversal" {
  val dir = scratchDir("static_backslash")
  val _ = createDir(dir + "/public")
  val _ = writeText(dir + "/secret.txt", "secret")
  var router = Web.create()
  router = Web.withStaticFiles(
    router,
    Web.StaticFiles(
      root = dir + "/public",
      mountPrefix = "",
      cacheControlSeconds = 60,
      fallbackToIndex = false
    )
  )
  val resp = Web.dispatch(router, getRequest("/..\\secret.txt"))
  assertEqualInt(resp.status, 404, "backslash traversal is not served")
}

test "static files: a directory link that leaves the root is not followed" {
  val dir = scratchDir("static_dir_link")
  removeTree(dir)
  val _ = createDir(dir + "/public")
  val _ = createDir(dir + "/outside")
  val _ = createDir(dir + "/public/inside")
  val _ = writeText(dir + "/public/inside/ok.txt", "fine to serve")
  val _ = writeText(dir + "/outside/inner.txt", "outside inner")
  linkDirectory(dir + "/outside", dir + "/public/linkdir")
  linkDirectory(dir + "/public/inside", dir + "/public/inlink")

  val router = serving(dir + "/public")
  assertEqualInt(
    Web.dispatch(router, getRequest("/linkdir/inner.txt")).status,
    404,
    "a path through a directory link to outside root is not served"
  )
  assertEqualInt(Web.dispatch(router, getRequest("/inlink/ok.txt")).status, 200, "a link inside root is followed")
  removeTree(dir)
}

test "static files: a root that is itself a directory link still serves its files" {
  val dir = scratchDir("static_linked_root")
  removeTree(dir)
  val _ = createDir(dir + "/real")
  val _ = writeText(dir + "/real/ok.txt", "fine to serve")
  val _ = writeText(dir + "/secret.txt", "top secret")
  linkDirectory(dir + "/real", dir + "/rootlink")

  val router = serving(dir + "/rootlink")
  assertEqualInt(Web.dispatch(router, getRequest("/ok.txt")).status, 200, "file under a linked root is served")
  assertEqualInt(
    Web.dispatch(router, getRequest("/../secret.txt")).status,
    404,
    "traversal from a linked root is refused"
  )
  removeTree(dir)
}

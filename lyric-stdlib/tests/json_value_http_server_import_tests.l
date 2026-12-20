//! tests/json_value_http_server_import_tests.l - `Std.JsonValue` and `Std.HttpServer` import together (#9069).
//! The JVM kernel of `Std.HttpServer` once declared an extern type named `JObject`, which made
//! the `JObject` case of `JsonValue` ambiguous (T0123) in any file importing both; the shared driver
//! replaced that kernel (D789), and this keeps the two importable side by side on every target
//! the stdlib suites run.
@test_module
package Std.JsonValue.HttpServerImportTests

import Std.Collections
import Std.Core
import Std.Testing
import Std.HttpServer
import Std.JsonValue

test "JObject names the JsonValue case when Std.HttpServer is imported too" {
  val v: JsonValue = JObject(fields = [JsonField(name = "ok", value = JBool(value = true))])
  match v {
    case JObject(fields) -> assertEqualInt(fields.count, 1, "one field")
    case _ -> assertTrue(false, "expected a JObject")
  }
  assertEqual(writeValue(v), "{\"ok\":true}", "written compactly")
}

//! stdlib/tests/xml_tests.l — Tests for Std.Xml.
//!
//! Covers: document parsing, self-closing elements, nested elements,
//! text content, attributes, entity references, CDATA, comments,
//! XML declaration, findFirst/findAll, and error cases.
package Std.Xml.Tests

import Std.Core
import Std.Collections
import Std.Xml
import Std.Testing

func testSelfClosing(): Unit {
  match parseXml("<br/>") {
    case Err(e) -> assertTrue(false, "self-closing: " + XmlError.message(e))
    case Ok(doc) -> {
      val root = documentRoot(doc)
      match elementTag(root) {
        case Some(t) -> assertTrue(t == "br", "self-closing tag")
        case None -> assertTrue(false, "self-closing: expected element")
      }
      assertEqualInt(elementChildren(root).count, 0, "self-closing has no children")
    }
  }
}

func testTextContent(): Unit {
  match parseXml("<msg>hello world</msg>") {
    case Err(e) -> assertTrue(false, "text: " + XmlError.message(e))
    case Ok(doc) -> {
      val root = documentRoot(doc)
      assertTrue(textContent(root) == "hello world", "text content")
    }
  }
}

func testAttributes(): Unit {
  match parseXml("<a x=\"1\" y=\"hello\" z='bye'/>") {
    case Err(e) -> assertTrue(false, "attrs: " + XmlError.message(e))
    case Ok(doc) -> {
      val root = documentRoot(doc)
      match getAttribute(root, "x") {
        case Some(v) -> assertTrue(v == "1", "attr x")
        case None -> assertTrue(false, "attr x missing")
      }
      match getAttribute(root, "y") {
        case Some(v) -> assertTrue(v == "hello", "attr y")
        case None -> assertTrue(false, "attr y missing")
      }
      match getAttribute(root, "z") {
        case Some(v) -> assertTrue(v == "bye", "attr z single-quote")
        case None -> assertTrue(false, "attr z missing")
      }
      assertTrue(isNone(getAttribute(root, "missing")), "missing attr is None")
    }
  }
}

func testNestedElements(): Unit {
  match parseXml("<root><a>1</a><b>2</b><c/></root>") {
    case Err(e) -> assertTrue(false, "nested: " + XmlError.message(e))
    case Ok(doc) -> {
      val root = documentRoot(doc)
      val kids = elementChildren(root)
      assertEqualInt(kids.count, 3, "nested child count")
      assertTrue(textContent(kids[0]) == "1", "child a")
      assertTrue(textContent(kids[1]) == "2", "child b")
      assertEqualInt(elementChildren(kids[2]).count, 0, "child c empty")
    }
  }
}

func testDeepNesting(): Unit {
  match parseXml("<a><b><c><d>leaf</d></c></b></a>") {
    case Err(e) -> assertTrue(false, "deep: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "leaf", "deep text")
  }
}

func testEntityRefs(): Unit {
  match parseXml("<e>&amp;&lt;&gt;&apos;&quot;</e>") {
    case Err(e) -> assertTrue(false, "entity: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "&<>'\"", "entity refs")
  }
}

func testNumericEntities(): Unit {
  match parseXml("<e>&#65;&#x42;</e>") {
    case Err(e) -> assertTrue(false, "numeric entity: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "AB", "numeric entities")
  }
}

// Astral-plane (> U+FFFF) numeric references must decode to the whole code
// point (a UTF-16 surrogate pair in the String), not panic through a
// per-half `Std.Char.fromInt` call.
func testAstralNumericEntities(): Unit {
  // U+1F600 GRINNING FACE, decimal and hex forms.
  match parseXml("<e>&#128512;</e>") {
    case Err(e) -> assertTrue(false, "astral decimal entity: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "😀", "astral decimal entity")
  }
  match parseXml("<e>&#x1F600;</e>") {
    case Err(e) -> assertTrue(false, "astral hex entity: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "😀", "astral hex entity")
  }
  // Out-of-range and Int-overflowing references fail closed with an Err, not a panic.
  match parseXml("<e>&#x110000;</e>") {
    case Err(_) -> assertTrue(true, "out-of-range entity rejected")
    case Ok(_) -> assertTrue(false, "out-of-range entity should be rejected")
  }
  match parseXml("<e>&#x100000041;</e>") {
    case Err(_) -> assertTrue(true, "overflowing entity rejected")
    case Ok(_) -> assertTrue(false, "overflowing entity should be rejected")
  }
  // #7251: a reference must name an XML 1.0 Char.
  val illegal = ["&#0;", "&#x0;", "&#1;", "&#x1F;", "&#xD800;", "&#xFFFE;", "&#xFFFF;"]
  var i = 0
  while i < illegal.length {
    match parseXml("<e>" + illegal[i] + "</e>") {
      case Err(_) -> assertTrue(true, "non-Char entity rejected")
      case Ok(_) -> assertTrue(false, "non-Char entity should be rejected: " + illegal[i])
    }
    i = i + 1
  }
  // A BMP reference decodes to its one character.
  match parseXml("<e>&#xE9;</e>") {
    case Err(e) -> assertTrue(false, "BMP hex entity: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "é", "BMP hex entity")
  }
  // XML character references name scalar values, so an astral character
  // cannot be spelled as two surrogate references: a lone high, a lone low,
  // a high+low pair and a reversed pair are all rejected (#7252).
  val surrogateRefs = ["&#xD83D;", "&#xDE00;", "&#xD83D;&#xDE00;", "&#xDE00;&#xD83D;"]
  var j = 0
  while j < surrogateRefs.length {
    match parseXml("<e>" + surrogateRefs[j] + "</e>") {
      case Err(_) -> assertTrue(true, "surrogate entity rejected")
      case Ok(_) -> assertTrue(false, "surrogate entity should be rejected: " + surrogateRefs[j])
    }
    j = j + 1
  }
  match parseXml("<e>&#9;&#xA;&#13;&#x20;&#xFFFD;</e>") {
    case Err(e) -> assertTrue(false, "TAB/LF/CR/space/U+FFFD entities: " + XmlError.message(e))
    case Ok(doc) -> assertTrue(textContent(documentRoot(doc)) == "\t\n\r �", "the five allowed references decode")
  }
}

func testEntityInAttr(): Unit {
  match parseXml("<e val=\"a&amp;b\"/>") {
    case Err(e) -> assertTrue(false, "entity in attr: " + XmlError.message(e))
    case Ok(doc) -> {
      match getAttribute(documentRoot(doc), "val") {
        case Some(v) -> assertTrue(v == "a&b", "entity in attribute value")
        case None -> assertTrue(false, "val attr missing")
      }
    }
  }
  // #5713: attribute values route through the same `xCollectText` entity
  // decoder as text content, so an out-of-range numeric entity in an
  // attribute must be rejected too, not swallowed.
  match parseXml("<e val=\"&#x110000;\"/>") {
    case Err(_) -> assertTrue(true, "out-of-range entity in attribute rejected")
    case Ok(_) -> assertTrue(false, "out-of-range entity in attribute should be rejected")
  }
}

func testComment(): Unit {
  match parseXml("<r><!-- a comment --><a/></r>") {
    case Err(e) -> assertTrue(false, "comment: " + XmlError.message(e))
    case Ok(doc) -> {
      val kids = elementChildren(documentRoot(doc))
      assertEqualInt(kids.count, 2, "comment + element = 2 children")
    }
  }
}

func testCData(): Unit {
  match parseXml("<r><![CDATA[<not-a-tag> & not-entity]]></r>") {
    case Err(e) -> assertTrue(false, "cdata: " + XmlError.message(e))
    case Ok(doc) -> {
      val t = textContent(documentRoot(doc))
      assertTrue(t == "<not-a-tag> & not-entity", "cdata content preserved")
    }
  }
}

func testXmlDeclaration(): Unit {
  match parseXml("<?xml version=\"1.0\" encoding=\"UTF-8\"?><root/>") {
    case Err(e) -> assertTrue(false, "xml decl: " + XmlError.message(e))
    case Ok(doc) -> {
      match elementTag(documentRoot(doc)) {
        case Some(t) -> assertTrue(t == "root", "root after xml decl")
        case None -> assertTrue(false, "xml decl: expected element")
      }
    }
  }
}

func testDocType(): Unit {
  match parseXml("<!DOCTYPE html><html><body/></html>") {
    case Err(e) -> assertTrue(false, "doctype: " + XmlError.message(e))
    case Ok(doc) -> {
      match elementTag(documentRoot(doc)) {
        case Some(t) -> assertTrue(t == "html", "root after DOCTYPE")
        case None -> assertTrue(false, "doctype: expected element")
      }
    }
  }
}

func testFindFirst(): Unit {
  match parseXml("<root><a><b id=\"1\"/></a><b id=\"2\"/></root>") {
    case Err(e) -> assertTrue(false, "findFirst: " + XmlError.message(e))
    case Ok(doc) -> {
      match findFirst(documentRoot(doc), "b") {
        case None -> assertTrue(false, "findFirst b: not found")
        case Some(n) -> {
          match getAttribute(n, "id") {
            case Some(v) -> assertTrue(v == "1", "findFirst returns first depth-first match")
            case None -> assertTrue(false, "findFirst: id attr missing")
          }
        }
      }
      // Note: this call site DOES use generic `isNone[XmlNode]` and compiles
      // fine — the #5735 monomorphizer bug that forced `Std.Xml.findFirst` off
      // `isNone` is context-specific (it manifested only for findFirst's own
      // recursive, bundle-compiled call site), not universal to
      // `isNone[reference-type]`.  See #5735.
      assertTrue(isNone(findFirst(documentRoot(doc), "z")), "findFirst missing tag")
    }
  }
}

func testFindAll(): Unit {
  match parseXml("<root><item>a</item><item>b</item><sub><item>c</item></sub></root>") {
    case Err(e) -> assertTrue(false, "findAll: " + XmlError.message(e))
    case Ok(doc) -> {
      val items = findAll(documentRoot(doc), "item")
      assertEqualInt(items.count, 3, "findAll count")
      assertTrue(textContent(items[0]) == "a", "findAll[0]")
      assertTrue(textContent(items[1]) == "b", "findAll[1]")
      assertTrue(textContent(items[2]) == "c", "findAll[2]")
    }
  }
}

func testMixedContent(): Unit {
  match parseXml("<p>Hello <b>world</b>!</p>") {
    case Err(e) -> assertTrue(false, "mixed: " + XmlError.message(e))
    case Ok(doc) -> {
      assertTrue(textContent(documentRoot(doc)) == "Hello world!", "mixed content text")
      val kids = elementChildren(documentRoot(doc))
      assertEqualInt(kids.count, 3, "mixed: text + element + text")
    }
  }
}

func testErrorMismatched(): Unit {
  match parseXml("<a><b></a>") {
    case Err(e) -> {
      val msg = XmlError.message(e)
      assertTrue(msg.length > 0, "mismatched tag error has message")
    }
    case Ok(_) -> assertTrue(false, "should fail on mismatched tags")
  }
}

func testErrorEmpty(): Unit {
  match parseXml("") {
    case Err(e) -> assertTrue(XmlError.message(e).length > 0, "empty doc error")
    case Ok(_) -> assertTrue(false, "empty doc should fail")
  }
}

func testElementChildren(): Unit {
  match parseXml("<ul><li/><li/><li/></ul>") {
    case Err(e) -> assertTrue(false, "children: " + XmlError.message(e))
    case Ok(doc) -> {
      val root = documentRoot(doc)
      assertEqualInt(elementChildren(root).count, 3, "three li children")
      assertEqualInt(elementChildren(elementChildren(root)[0]).count, 0, "li has no children")
    }
  }
}

// ── Depth guard (#583) ─────────────────────────────────────────────────────────
func testXmlDepthGuard(): Unit {
  // 2000 nested elements must be rejected by the depth guard.
  var open = ""
  var close = ""
  var d = 0
  while d < 2000 {
    open = open + "<a>"
    close = "</" + "a>" + close
    d = d + 1
  }
  match parseXml(open + close) {
    case Err(e) -> assertTrue(XmlError.message(e).length > 0, "XML depth guard fires on 2000-deep document")
    case Ok(_) -> assertTrue(false, "2000-deep XML must be rejected")
  }
}

func testXmlDepthBoundary(): Unit {
  // A shallow document (100 levels) is well within the depth limit.
  var open = ""
  var close = ""
  var d = 0
  while d < 100 {
    open = open + "<a>"
    close = "</" + "a>" + close
    d = d + 1
  }
  match parseXml(open + close) {
    case Err(e) -> assertTrue(false, "100-deep XML should parse: " + XmlError.message(e))
    case Ok(_) -> assertTrue(true, "100-deep XML parsed ok")
  }
}

func main(): Unit {
  testSelfClosing()
  testTextContent()
  testAttributes()
  testNestedElements()
  testDeepNesting()
  testEntityRefs()
  testNumericEntities()
  testAstralNumericEntities()
  testEntityInAttr()
  testComment()
  testCData()
  testXmlDeclaration()
  testDocType()
  testFindFirst()
  testFindAll()
  testMixedContent()
  testErrorMismatched()
  testErrorEmpty()
  testElementChildren()
  testXmlDepthGuard()
  testXmlDepthBoundary()
  println("xml_tests: ok")
}

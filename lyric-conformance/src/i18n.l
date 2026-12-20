//! Testing.Conformance.I18n — conformance suite for `I18n.TranslationStore`.
//!
//! `run(factory)`: `factory(entries)` returns a store already holding
//! `entries`.  The interface has no mutating operation (a store is populated
//! when it is built, from JSON or files, or by a test double), so every case
//! seeds its store through the factory.
//!
//! What it pins is what the interface documents: an exact `(locale, key)`
//! match wins; a regional locale falls back to its language; a key with no
//! translation comes back as the key itself; `{name}` placeholders are
//! substituted once, unknown ones are left as written, and substitution that
//! would pass `maxSubstitutionOutputLength` returns the template unchanged;
//! `availableLocales` lists every locale with at least one key.  `hasKey` is
//! pinned for exact matches only: whether it follows the language fallback is
//! not stated by the interface, so the suite does not ask.
@runtime_checked
@io
package Testing.Conformance.I18n

import Std.Core
import Std.Collections
import Testing.Conformance
import I18n as I18nLib

/// One translation to seed a store with: `locale` is a BCP 47 tag.
@stable(since = "0.1")
pub record Entry {
  locale: String
  key: String
  text: String
}

/// Build an `Entry`.
@stable(since = "0.1")
pub func entry(locale: in String, key: in String, text: in String): Entry {
  return Entry(locale = locale, key = key, text = text)
}

/// Run the `TranslationStore` contract against stores from `factory`.
@stable(since = "0.1")
pub func run(factory: (slice[Entry]) -> I18nLib.TranslationStore): Checks {
  val c = newChecks("TranslationStore")
  runCase(c, "an exact locale match returns its text", { -> exact(c, factory(fixture())) })
  runCase(c, "locales do not leak into each other", { -> separateLocales(c, factory(fixture())) })
  runCase(c, "a regional locale falls back to its language", { -> languageFallback(c, factory(fixture())) })
  runCase(c, "an exact regional match beats the language", { -> regionBeatsLanguage(c, factory(fixture())) })
  runCase(c, "a key with no translation comes back as the key", { -> missingKey(c, factory(fixture())) })
  runCase(c, "a locale with no translations returns the key", { -> missingLocale(c, factory(fixture())) })
  runCase(c, "hasKey reports registered and unregistered keys", { -> hasKeys(c, factory(fixture())) })
  runCase(c, "availableLocales lists every locale that has a key", { -> locales(c, factory(fixture())) })
  runCase(c, "an empty store has no locales and returns every key", { -> emptyStore(c, factory([])) })
  runCase(c, "translateWith substitutes placeholders", { -> substitution(c, factory(fixture())) })
  runCase(c, "an unknown placeholder is left as written", { -> unknownPlaceholder(c, factory(fixture())) })
  runCase(c, "substituted values are not expanded again", { -> noRescan(c, factory(fixture())) })
  runCase(c, "translateWith falls back like translate", { -> substitutionFallback(c, factory(fixture())) })
  runCase(c, "translateWith of a missing key returns the key", { -> substitutionMissing(c, factory(fixture())) })
  runCase(c, "substitution past the output bound returns the template", { -> outputBound(c, factory(fixture())) })
  return c
}

func fixture(): slice[Entry] {
  return [
    entry("en", "greeting", "Hello, {name}!"),
    entry("en", "farewell", "Goodbye"),
    entry("en", "color", "color"),
    entry("en", "pair", "{a} and {b}"),
    entry("fr", "greeting", "Bonjour, {name}!"),
    entry("en-GB", "color", "colour"),
    entry("es", "farewell", "Adios")
  ]
}

func loc(tag: in String): I18nLib.Locale {
  return I18nLib.makeLocale(tag)
}

func vars1(name: in String, value: in String): Map[String, String] {
  val m: Map[String, String] = newMap()
  m[name] = value
  return m
}

func exact(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("farewell", loc("en")), "Goodbye", "en farewell")
  expectEqual(c, store.translate("farewell", loc("es")), "Adios", "es farewell")
  expectEqual(c, store.translate("color", loc("en-GB")), "colour", "en-GB color")
}

func separateLocales(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("greeting", loc("fr")), "Bonjour, {name}!", "the fr text, unsubstituted")
  expectEqual(c, store.translate("greeting", loc("en")), "Hello, {name}!", "the en text")
}

func languageFallback(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("farewell", loc("en-US")), "Goodbye", "en-US falls back to en")
  expectEqual(c, store.translate("greeting", loc("fr-CA")), "Bonjour, {name}!", "fr-CA falls back to fr")
}

func regionBeatsLanguage(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("color", loc("en-GB")), "colour", "en-GB has its own text")
  expectEqual(c, store.translate("color", loc("en-US")), "color", "en-US uses the en text")
}

func missingKey(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("no.such.key", loc("en")), "no.such.key", "an unknown key degrades to itself")
  expectEqual(
    c,
    store.translate("no.such.key", loc("en-GB")),
    "no.such.key",
    "an unknown key in a region degrades to itself"
  )
}

func missingLocale(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translate("farewell", loc("de")), "farewell", "a locale with no translations returns the key")
  expectEqual(c, store.translate("farewell", loc("fr")), "farewell", "a key only another locale has returns the key")
}

func hasKeys(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectTrue(c, store.hasKey("farewell", loc("en")), "en farewell is registered")
  expectTrue(c, store.hasKey("greeting", loc("fr")), "fr greeting is registered")
  expectTrue(c, not store.hasKey("no.such.key", loc("en")), "an unknown key is not registered")
  expectTrue(c, not store.hasKey("greeting", loc("de")), "a locale with no translations has no key")
  expectTrue(c, not store.hasKey("farewell", loc("fr")), "fr has no farewell")
}

func localeSet(store: in I18nLib.TranslationStore): List[String] {
  val keys: List[String] = newList()
  for l in store.availableLocales() {
    keys.add(I18nLib.localeKey(l))
  }
  return keys
}

func listHas(items: in List[String], wanted: in String): Bool {
  for it in items.toArray() {
    if it == wanted {
      return true
    }
  }
  return false
}

func locales(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  val got = localeSet(store)
  expectEqualInt(c, got.count, 4, "four locales have keys")
  expectTrue(c, listHas(got, "en"), "en is available")
  expectTrue(c, listHas(got, "fr"), "fr is available")
  expectTrue(c, listHas(got, "es"), "es is available")
  expectTrue(c, listHas(got, "en-GB"), "en-GB is available")
  expectTrue(c, not listHas(got, "de"), "de is not available")
}

func emptyStore(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqualInt(c, store.availableLocales().length, 0, "an empty store has no locales")
  expectEqual(c, store.translate("greeting", loc("en")), "greeting", "an empty store returns the key")
  expectTrue(c, not store.hasKey("greeting", loc("en")), "an empty store has no keys")
}

func substitution(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(c, store.translateWith("greeting", loc("en"), vars1("name", "Alice")), "Hello, Alice!", "en greeting")
  expectEqual(c, store.translateWith("greeting", loc("fr"), vars1("name", "Alice")), "Bonjour, Alice!", "fr greeting")
  val both: Map[String, String] = newMap()
  both["a"] = "x"
  both["b"] = "y"
  expectEqual(c, store.translateWith("pair", loc("en"), both), "x and y", "two placeholders")
  expectEqual(
    c,
    store.translateWith("farewell", loc("en"), vars1("name", "Alice")),
    "Goodbye",
    "no placeholders, unused vars"
  )
}

func unknownPlaceholder(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(
    c,
    store.translateWith("greeting", loc("en"), vars1("other", "Alice")),
    "Hello, {name}!",
    "a placeholder with no value stays as written"
  )
  val empty: Map[String, String] = newMap()
  expectEqual(c, store.translateWith("greeting", loc("en"), empty), "Hello, {name}!", "no vars at all")
}

func noRescan(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  val m: Map[String, String] = newMap()
  m["a"] = "{b}"
  m["b"] = "y"
  expectEqual(
    c,
    store.translateWith("pair", loc("en"), m),
    "{b} and y",
    "a value that looks like a placeholder is inserted as is"
  )
}

func substitutionFallback(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(
    c,
    store.translateWith("greeting", loc("en-US"), vars1("name", "Bob")),
    "Hello, Bob!",
    "en-US substitutes into the en text"
  )
}

func substitutionMissing(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  expectEqual(
    c,
    store.translateWith("no.such.key", loc("en"), vars1("name", "Bob")),
    "no.such.key",
    "a missing key is returned as the key"
  )
}

func repeatDoubled(unit: in String, times: in Int): String {
  var s = unit
  var i = 0
  while i < times {
    s = s + s
    i = i + 1
  }
  return s
}

func outputBound(c: in Checks, store: in I18nLib.TranslationStore): Unit {
  // 2^20 = maxSubstitutionOutputLength characters; with the template's other
  // text the expansion is past the bound.
  val big = repeatDoubled("a", 20)
  expectEqualInt(c, big.length, I18nLib.maxSubstitutionOutputLength, "the value is exactly the bound")
  expectEqual(
    c,
    store.translateWith("greeting", loc("en"), vars1("name", big)),
    "Hello, {name}!",
    "an expansion past the bound returns the template unchanged"
  )
}

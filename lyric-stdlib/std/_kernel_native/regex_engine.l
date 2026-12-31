//! std/_kernel_native/regex_engine.l - the regular expression engine of `--target native`.
//!
//! A backtracking matcher over Unicode code points with .NET's syntax and rules: unnamed groups are numbered
//! before named ones, `\d`, `\w`, `\s` and `\p{..}` follow Unicode general categories, and replacement templates
//! use `$1`, `${name}`, `$&`, `` $` ``, `$'`, `$+`, `$_` and `$$`.  `Std.RegexHost` is its only user.
//!
//! Supported: literals and escapes, `.`, classes, anchors, word boundaries, capturing, named and non-capturing
//! groups, lookahead, lookbehind, atomic groups, greedy and lazy quantifiers, backreferences and the inline
//! options `i`, `m`, `s` and `x`.  Anything else is rejected when the pattern is compiled.
//! Of .NET's constructs that leaves out numbered group names, balancing groups, conditionals, class
//! subtraction, `\G`, `\c` and named Unicode blocks.
@pure
package Std.RegexEngine

import Std.Core
import Std.Collections

/// What the matcher needs to know about code points, supplied by the host.
pub record Unicode {
  category: (Int) -> Int
  lower: (Int) -> Int
  upper: (Int) -> Int
}

// ── Syntax tree ────────────────────────────────────────────────────────────
record Flags {
  ignoreCase: Bool
  multiline: Bool
  dotAll: Bool
  extended: Bool
}

pub union ClassItem {
  case ItemRange(lo: Int, hi: Int)
  /// The code points whose general category is in `mask` (or, negated, is not), plus `extra`.
  case ItemCategory(mask: Int, spaces: Bool, negated: Bool)
}

pub record ClassSet {
  items: List[ClassItem]
  negated: Bool
  ignoreCase: Bool
}

pub union Anchor {
  case LineStart(multiline: Bool)
  case LineEnd(multiline: Bool)
  case TextStart
  case TextEnd
  case TextEndOrFinalNewline
  case WordBoundary(negated: Bool)
}

union Node {
  case NLit(cp: Int, ignoreCase: Bool)
  case NAny(dotAll: Bool)
  case NSet(set: ClassSet)
  case NSeq(items: List[Node])
  case NAlt(branches: List[Node])
  /// A capturing group, `ref` indexing the parser's group table.
  case NGroup(ref: Int, body: Node)
  case NRepeat(body: Node, min: Int, max: Int, lazy: Bool)
  case NAssert(anchor: Anchor)
  case NLook(body: Node, ahead: Bool, negated: Bool)
  case NAtomic(body: Node)
  case NBackNumber(number: Int, ignoreCase: Bool)
  case NBackName(name: String, ignoreCase: Bool)
  case NEmpty
}

// ── Program ────────────────────────────────────────────────────────────────
pub union Inst {
  case IChar(cp: Int, ignoreCase: Bool)
  case IAny(dotAll: Bool)
  case ISet(set: ClassSet)
  case ISplit(first: Int, second: Int)
  case IJump(target: Int)
  case ISave(slot: Int)
  case IAssert(anchor: Anchor)
  case ILook(sub: Int, ahead: Bool, negated: Bool)
  case IAtomic(sub: Int)
  case IBack(group: Int, ignoreCase: Bool)
  case IMark(reg: Int)
  /// Leave the loop for `exit` when the iteration that began at register `reg` consumed nothing.
  case IProgress(reg: Int, exit: Int)
  case IMatch
}

/// A compiled pattern: the main program is `programs[0]`, lookarounds and atomic groups the others.
pub record Program {
  programs: List[List[Inst]]
  groupCount: Int
  registers: Int
  names: List[String]
  /// The number of the group each entry of `names` names.
  numbers: List[Int]
}

val maxInstructions: Int = 20000

val maxRepeat: Int = 1000

// ── Parser ─────────────────────────────────────────────────────────────────
record GroupInfo {
  name: String
  isNamed: Bool
}

record Parser {
  pat: slice[Int]
  groups: List[GroupInfo]
  var pos: Int
  var flags: Flags
  var error: String
  var depth: Int
}

func peek(p: in Parser): Int {
  if p.pos < p.pat.length {
    p.pat[p.pos]
  } else {
    -1
  }
}

func peekAt(p: in Parser, offset: in Int): Int {
  if p.pos + offset < p.pat.length {
    p.pat[p.pos + offset]
  } else {
    -1
  }
}

func advance(p: in Parser): Int {
  val c = peek(p)
  p.pos = p.pos + 1
  c
}

func failParse(p: in Parser, message: in String): Node {
  if p.error.length == 0 {
    p.error = message
  }
  p.pos = p.pat.length
  NEmpty
}

func cp(c: in Char): Int {
  c.toInt()
}

func parseAlternation(p: in Parser): Node {
  val branches: List[Node] = newList()
  branches.add(parseSequence(p))
  while peek(p) == cp('|') {
    val _ = advance(p)
    branches.add(parseSequence(p))
  }
  if branches.count == 1 {
    branches[0]
  } else {
    NAlt(branches = branches)
  }
}

func skipExtended(p: in Parser): Unit {
  if not p.flags.extended {
    return
  }
  while p.pos < p.pat.length {
    val c = peek(p)
    if c == cp(' ') or (c >= 9 and c <= 13) {
      p.pos = p.pos + 1
    } else if c == cp('#') {
      while p.pos < p.pat.length and peek(p) != cp('\n') {
        p.pos = p.pos + 1
      }
    } else {
      return
    }
  }
}

func parseSequence(p: in Parser): Node {
  val items: List[Node] = newList()
  while true {
    skipExtended(p)
    val c = peek(p)
    if c == -1 or c == cp('|') or c == cp(')') {
      break
    }
    val atom = parseAtom(p)
    skipExtended(p)
    items.add(parseQuantifier(p, atom))
  }
  if items.count == 1 {
    items[0]
  } else {
    NSeq(items = items)
  }
}

func isDigitCp(c: in Int): Bool {
  c >= 48 and c <= 57
}

/// The number at the cursor, or -1 when there is none; saturates above `maxRepeat`.
func readNumber(p: in Parser): Int {
  if not isDigitCp(peek(p)) {
    return -1
  }
  var n = 0
  while isDigitCp(peek(p)) {
    val d = advance(p) - 48
    if n <= maxRepeat {
      n = n * 10 + d
    }
  }
  n
}

func isQuantifierStart(p: in Parser): Bool {
  val c = peek(p)
  if c == cp('*') or c == cp('+') or c == cp('?') {
    return true
  }
  if c != cp('{') or not isDigitCp(peekAt(p, 1)) {
    return false
  }
  var i = 1
  while isDigitCp(peekAt(p, i)) {
    i = i + 1
  }
  if peekAt(p, i) == cp(',') {
    i = i + 1
    while isDigitCp(peekAt(p, i)) {
      i = i + 1
    }
  }
  peekAt(p, i) == cp('}')
}

func parseQuantifier(p: in Parser, atom: in Node): Node {
  if not isQuantifierStart(p) {
    return atom
  }
  var min = 0
  var max = -1
  val c = advance(p)
  if c == cp('+') {
    min = 1
  } else if c == cp('?') {
    max = 1
  } else if c == cp('{') {
    min = readNumber(p)
    max = min
    if peek(p) == cp(',') {
      val _ = advance(p)
      max = readNumber(p)
    }
    val _ = advance(p)
    if min > maxRepeat or max > maxRepeat {
      return failParse(p, "a repetition count above " + toString(maxRepeat))
    }
    if max >= 0 and max < min {
      return failParse(p, "a repetition whose upper bound is below its lower bound")
    }
  }
  var lazy = false
  if peek(p) == cp('?') {
    val _ = advance(p)
    lazy = true
  }
  skipExtended(p)
  if isQuantifierStart(p) {
    return failParse(p, "a quantifier following a quantifier")
  }
  NRepeat(body = atom, min = min, max = max, lazy = lazy)
}

func parseAtom(p: in Parser): Node {
  val c = peek(p)
  if isQuantifierStart(p) {
    return failParse(p, "a quantifier with nothing to repeat")
  }
  val _ = advance(p)
  if c == cp('.') {
    NAny(dotAll = p.flags.dotAll)
  } else if c == cp('^') {
    NAssert(anchor = LineStart(multiline = p.flags.multiline))
  } else if c == cp('$') {
    NAssert(anchor = LineEnd(multiline = p.flags.multiline))
  } else if c == cp('[') {
    parseClass(p)
  } else if c == cp('(') {
    parseGroup(p)
  } else if c == cp('\\') {
    parseEscape(p)
  } else {
    NLit(cp = c, ignoreCase = p.flags.ignoreCase)
  }
}

func readName(p: in Parser, close: in Int): String {
  var name = ""
  while p.pos < p.pat.length and peek(p) != close {
    val c = advance(p)
    if not isNameCp(c) {
      return ""
    }
    name = name + c.toChar().toString()
  }
  if peek(p) != close {
    return ""
  }
  val _ = advance(p)
  name
}

func isNameCp(c: in Int): Bool {
  isDigitCp(c) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95
}

func addGroup(p: in Parser, name: in String, isNamed: in Bool): Int {
  if isNamed {
    var i = 0
    while i < p.groups.count {
      if p.groups[i].isNamed and p.groups[i].name == name {
        return i
      }
      i = i + 1
    }
  }
  p.groups.add(GroupInfo(name = name, isNamed = isNamed))
  p.groups.count - 1
}

func closeGroup(p: in Parser, saved: in Flags): Bool {
  if peek(p) != cp(')') {
    val _ = failParse(p, "a group with no closing ')'")
    return false
  }
  val _ = advance(p)
  p.flags = saved
  p.depth = p.depth - 1
  true
}

func groupBody(p: in Parser, saved: in Flags): Node {
  val body = parseAlternation(p)
  val _ = closeGroup(p, saved)
  body
}

/// After the `(`.
func parseGroup(p: in Parser): Node {
  p.depth = p.depth + 1
  if p.depth > 200 {
    return failParse(p, "groups nested too deeply")
  }
  val saved = p.flags
  if peek(p) != cp('?') {
    val ref = addGroup(p, "", false)
    return NGroup(ref = ref, body = groupBody(p, saved))
  }
  val _ = advance(p)
  val c = advance(p)
  if c == cp(':') {
    groupBody(p, saved)
  } else if c == cp('=') {
    NLook(body = groupBody(p, saved), ahead = true, negated = false)
  } else if c == cp('!') {
    NLook(body = groupBody(p, saved), ahead = true, negated = true)
  } else if c == cp('>') {
    NAtomic(body = groupBody(p, saved))
  } else if c == cp('<') and (peek(p) == cp('=') or peek(p) == cp('!')) {
    val negated = advance(p) == cp('!')
    NLook(body = groupBody(p, saved), ahead = false, negated = negated)
  } else if c == cp('<') or c == cp('\'') {
    val name = readName(p, if c == cp('<') { cp('>') } else { cp('\'') })
    if name.length == 0 or isDigitCp(name[0].toInt()) {
      return failParse(p, "an invalid group name")
    }
    val ref = addGroup(p, name, true)
    NGroup(ref = ref, body = groupBody(p, saved))
  } else if c == cp('#') {
    while p.pos < p.pat.length and peek(p) != cp(')') {
      val _ = advance(p)
    }
    val _ = closeGroup(p, saved)
    NEmpty
  } else {
    p.pos = p.pos - 1
    parseOptions(p, saved)
  }
}

/// `(?imsx-imsx)` for the rest of the enclosing group, or `(?imsx-imsx:...)` for its own body.
func parseOptions(p: in Parser, saved: in Flags): Node {
  var ignoreCase = saved.ignoreCase
  var multiline = saved.multiline
  var dotAll = saved.dotAll
  var extended = saved.extended
  var on = true
  while true {
    val c = advance(p)
    if c == cp('-') {
      on = false
    } else if c == cp('i') {
      ignoreCase = on
    } else if c == cp('m') {
      multiline = on
    } else if c == cp('s') {
      dotAll = on
    } else if c == cp('x') {
      extended = on
    } else if c == cp(')') {
      p.flags = Flags(ignoreCase = ignoreCase, multiline = multiline, dotAll = dotAll, extended = extended)
      p.depth = p.depth - 1
      return NEmpty
    } else if c == cp(':') {
      p.flags = Flags(ignoreCase = ignoreCase, multiline = multiline, dotAll = dotAll, extended = extended)
      return groupBody(p, saved)
    } else {
      return failParse(p, "an unsupported group construct")
    }
  }
  NEmpty
}

func bit(category: in Int): Int {
  1.shl(category)
}

func bits(first: in Int, last: in Int): Int {
  var mask = 0
  var c = first
  while c <= last {
    mask = mask.or(bit(c))
    c = c + 1
  }
  mask
}

// General categories, numbered as lyric-rt's table: Lu Ll Lt Lm Lo (0-4), Mn Mc Me (5-7), Nd Nl No (8-10),
// Pc Pd Ps Pe Pi Pf Po (11-17), Sm Sc Sk So (18-21), Zs Zl Zp (22-24), Cc Cf Cs Co (25-28), unassigned (29).
func digitMask(): Int {
  bit(8)
}

func wordMask(): Int {
  bits(0, 4).or(bit(5)).or(bit(8)).or(bit(11))
}

func categoryMask(name: in String): Int {
  val names = [
    "Lu",
    "Ll",
    "Lt",
    "Lm",
    "Lo",
    "Mn",
    "Mc",
    "Me",
    "Nd",
    "Nl",
    "No",
    "Pc",
    "Pd",
    "Ps",
    "Pe",
    "Pi",
    "Pf",
    "Po",
    "Sm",
    "Sc",
    "Sk",
    "So",
    "Zs",
    "Zl",
    "Zp",
    "Cc",
    "Cf",
    "Cs",
    "Co",
    "Cn"
  ]
  var i = 0
  while i < names.length {
    if names[i] == name {
      return bit(i)
    }
    i = i + 1
  }
  if name == "L" {
    bits(0, 4)
  } else if name == "M" {
    bits(5, 7)
  } else if name == "N" {
    bits(8, 10)
  } else if name == "P" {
    bits(11, 17)
  } else if name == "S" {
    bits(18, 21)
  } else if name == "Z" {
    bits(22, 24)
  } else if name == "C" {
    bits(25, 29)
  } else {
    0
  }
}

func shorthand(c: in Int): Option[ClassItem] {
  if c == cp('d') or c == cp('D') {
    Some(value = ItemCategory(mask = digitMask(), spaces = false, negated = c == cp('D')))
  } else if c == cp('w') or c == cp('W') {
    Some(value = ItemCategory(mask = wordMask(), spaces = false, negated = c == cp('W')))
  } else if c == cp('s') or c == cp('S') {
    Some(value = ItemCategory(mask = bits(22, 24), spaces = true, negated = c == cp('S')))
  } else {
    None
  }
}

/// `{Name}` after `\p` or `\P`.
func parseProperty(p: in Parser, negated: in Bool): Option[ClassItem] {
  if peek(p) != cp('{') {
    return None
  }
  val _ = advance(p)
  val name = readName(p, cp('}'))
  val mask = categoryMask(name)
  if mask == 0 {
    return None
  }
  Some(value = ItemCategory(mask = mask, spaces = false, negated = negated))
}

func hexValue(c: in Int): Int {
  if isDigitCp(c) {
    c - 48
  } else if c >= 97 and c <= 102 {
    c - 87
  } else if c >= 65 and c <= 70 {
    c - 55
  } else {
    -1
  }
}

func readHex(p: in Parser, count: in Int): Int {
  var v = 0
  var i = 0
  while i < count {
    val d = hexValue(advance(p))
    if d < 0 {
      return -1
    }
    v = v * 16 + d
    i = i + 1
  }
  v
}

/// The code point a character escape names, or -1 when the escape is not one.
func characterEscape(p: in Parser, c: in Int): Int {
  if c == cp('n') {
    10
  } else if c == cp('r') {
    13
  } else if c == cp('t') {
    9
  } else if c == cp('f') {
    12
  } else if c == cp('v') {
    11
  } else if c == cp('a') {
    7
  } else if c == cp('e') {
    27
  } else if c == cp('x') {
    readHex(p, 2)
  } else if c == cp('u') {
    readHex(p, 4)
  } else if c == cp('0') {
    var v = 0
    var i = 0
    while i < 2 and peek(p) >= 48 and peek(p) <= 55 {
      v = v * 8 + (advance(p) - 48)
      i = i + 1
    }
    v
  } else if c < 0 or isNameCp(c) {
    -1
  } else {
    c
  }
}

func singleItem(p: in Parser, item: in ClassItem): Node {
  val items: List[ClassItem] = newList()
  items.add(item)
  NSet(set = ClassSet(items = items, negated = false, ignoreCase = p.flags.ignoreCase))
}

func parseEscape(p: in Parser): Node {
  val c = advance(p)
  match shorthand(c) {
    case Some(item) -> return singleItem(p, item)
    case None -> ()
  }
  if c == cp('p') or c == cp('P') {
    return match parseProperty(p, c == cp('P')) {
      case Some(item) -> singleItem(p, item)
      case None -> failParse(p, "an unsupported '\\p' property")
    }
  }
  if c == cp('b') or c == cp('B') {
    NAssert(anchor = WordBoundary(negated = c == cp('B')))
  } else if c == cp('A') {
    NAssert(anchor = TextStart)
  } else if c == cp('z') {
    NAssert(anchor = TextEnd)
  } else if c == cp('Z') {
    NAssert(anchor = TextEndOrFinalNewline)
  } else if c >= 49 and c <= 57 {
    var n = c - 48
    while isDigitCp(peek(p)) and n <= 1000 {
      n = n * 10 + (advance(p) - 48)
    }
    NBackNumber(number = n, ignoreCase = p.flags.ignoreCase)
  } else if c == cp('k') and (peek(p) == cp('<') or peek(p) == cp('\'')) {
    val close = if advance(p) == cp('<') { cp('>') } else { cp('\'') }
    val name = readName(p, close)
    if name.length == 0 {
      return failParse(p, "an invalid backreference name")
    }
    NBackName(name = name, ignoreCase = p.flags.ignoreCase)
  } else {
    val literal = characterEscape(p, c)
    if literal < 0 {
      failParse(p, "an unrecognised escape")
    } else {
      NLit(cp = literal, ignoreCase = p.flags.ignoreCase)
    }
  }
}

/// One class member: a code point (`lo >= 0`) or a category item.
record ClassAtom {
  lo: Int
  item: Option[ClassItem]
}

func classAtom(p: in Parser): ClassAtom {
  val c = advance(p)
  if c != cp('\\') {
    return ClassAtom(lo = c, item = None)
  }
  val e = advance(p)
  match shorthand(e) {
    case Some(item) -> return ClassAtom(lo = -1, item = Some(value = item))
    case None -> ()
  }
  if e == cp('p') or e == cp('P') {
    return match parseProperty(p, e == cp('P')) {
      case Some(item) -> ClassAtom(lo = -1, item = Some(value = item))
      case None -> {
        val _ = failParse(p, "an unsupported '\\p' property")
        ClassAtom(lo = 0, item = None)
      }
    }
  }
  val literal = if e == cp('b') { 8 } else { characterEscape(p, e) }
  if literal < 0 {
    val _ = failParse(p, "an unrecognised escape in a class")
    return ClassAtom(lo = 0, item = None)
  }
  ClassAtom(lo = literal, item = None)
}

/// After the `[`.
func parseClass(p: in Parser): Node {
  val items: List[ClassItem] = newList()
  var negated = false
  if peek(p) == cp('^') {
    val _ = advance(p)
    negated = true
  }
  var first = true
  while true {
    if p.pos >= p.pat.length {
      return failParse(p, "a class with no closing ']'")
    }
    if peek(p) == cp(']') and not first {
      val _ = advance(p)
      break
    }
    if peek(p) == cp('-') and peekAt(p, 1) == cp('[') and not first {
      return failParse(p, "class subtraction is not supported")
    }
    first = false
    val a = classAtom(p)
    match a.item {
      case Some(item) -> items.add(item)
      case None -> {
        if peek(p) == cp('-') and peekAt(p, 1) != cp(']') and peekAt(p, 1) != -1 and peekAt(p, 1) != cp('[') {
          val _ = advance(p)
          val b = classAtom(p)
          if isSome(b.item) {
            return failParse(p, "a class range that ends in a class")
          }
          if b.lo < a.lo {
            return failParse(p, "a class range in reverse order")
          }
          items.add(ItemRange(lo = a.lo, hi = b.lo))
        } else {
          items.add(ItemRange(lo = a.lo, hi = a.lo))
        }
      }
    }
  }
  NSet(set = ClassSet(items = items, negated = negated, ignoreCase = p.flags.ignoreCase))
}

// ── Compiler ───────────────────────────────────────────────────────────────
record Compiler {
  programs: List[List[Inst]]
  /// The number of each entry of the parser's group table.
  numbers: List[Int]
  groups: List[GroupInfo]
  groupCount: Int
  var registers: Int
  var instructions: Int
  var error: String
}

func emit(c: in Compiler, code: in List[Inst], inst: in Inst): Int {
  c.instructions = c.instructions + 1
  if c.instructions > maxInstructions and c.error.length == 0 {
    c.error = "a pattern too large to compile"
  }
  code.add(inst)
  code.count - 1
}

func compileInto(c: in Compiler, code: in List[Inst], n: in Node): Unit {
  if c.error.length > 0 {
    return
  }
  match n {
    case NLit(value, ignoreCase) -> {
      val _ = emit(c, code, IChar(cp = value, ignoreCase = ignoreCase))
    }
    case NAny(dotAll) -> {
      val _ = emit(c, code, IAny(dotAll = dotAll))
    }
    case NSet(set) -> {
      val _ = emit(c, code, ISet(set = set))
    }
    case NSeq(items) -> {
      for item in items {
        compileInto(c, code, item)
      }
    }
    case NAlt(branches) -> compileAlt(c, code, branches)
    case NGroup(ref, body) -> {
      val number = c.numbers[ref]
      val _ = emit(c, code, ISave(slot = number * 2))
      compileInto(c, code, body)
      val _ = emit(c, code, ISave(slot = number * 2 + 1))
    }
    case NRepeat(body, min, max, lazy) -> compileRepeat(c, code, body, min, max, lazy)
    case NAssert(anchor) -> {
      val _ = emit(c, code, IAssert(anchor = anchor))
    }
    case NLook(body, ahead, negated) -> {
      val sub = compileSub(c, body)
      val _ = emit(c, code, ILook(sub = sub, ahead = ahead, negated = negated))
    }
    case NAtomic(body) -> {
      val sub = compileSub(c, body)
      val _ = emit(c, code, IAtomic(sub = sub))
    }
    case NBackNumber(number, ignoreCase) -> {
      if number > c.groupCount {
        c.error = "a backreference to group " + toString(number) + ", which does not exist"
      }
      val _ = emit(c, code, IBack(group = number, ignoreCase = ignoreCase))
    }
    case NBackName(name, ignoreCase) -> {
      var number = -1
      var i = 0
      while i < c.groups.count {
        if c.groups[i].isNamed and c.groups[i].name == name {
          number = c.numbers[i]
        }
        i = i + 1
      }
      if number < 0 {
        c.error = "a backreference to group '" + name + "', which does not exist"
      }
      val _ = emit(c, code, IBack(group = number, ignoreCase = ignoreCase))
    }
    case NEmpty -> ()
  }
}

func compileSub(c: in Compiler, body: in Node): Int {
  val code: List[Inst] = newList()
  c.programs.add(code)
  val index = c.programs.count - 1
  compileInto(c, code, body)
  val _ = emit(c, code, IMatch)
  index
}

func compileAlt(c: in Compiler, code: in List[Inst], branches: in List[Node]): Unit {
  val exits: List[Int] = newList()
  var i = 0
  while i < branches.count {
    if i + 1 < branches.count {
      val split = emit(c, code, ISplit(first = code.count + 1, second = 0))
      compileInto(c, code, branches[i])
      exits.add(emit(c, code, IJump(target = 0)))
      code[split] = ISplit(first = split + 1, second = code.count)
    } else {
      compileInto(c, code, branches[i])
    }
    i = i + 1
  }
  for e in exits {
    code[e] = IJump(target = code.count)
  }
}

func orderedSplit(lazy: in Bool, body: in Int, exit: in Int): Inst {
  if lazy {
    ISplit(first = exit, second = body)
  } else {
    ISplit(first = body, second = exit)
  }
}

/// One iteration after which an iteration that consumed nothing leaves the repeat (the jump's target is
/// filled in when the end of the repeat is known).
func compileIteration(c: in Compiler, code: in List[Inst], body: in Node, reg: in Int, exits: in List[Int]): Unit {
  val _ = emit(c, code, IMark(reg = reg))
  compileInto(c, code, body)
  exits.add(emit(c, code, IProgress(reg = reg, exit = 0)))
}

/// As .NET does, once an iteration matches nothing no further optional iteration is tried.
func compileRepeat(c: in Compiler, code: in List[Inst], body: in Node, min: in Int, max: in Int, lazy: in Bool): Unit {
  val reg = c.registers
  c.registers = c.registers + 1
  val exits: List[Int] = newList()
  var i = 0
  while i < min and c.error.length == 0 {
    if i == min - 1 and max != min {
      compileIteration(c, code, body, reg, exits)
    } else {
      compileInto(c, code, body)
    }
    i = i + 1
  }
  if max < 0 {
    val head = emit(c, code, IJump(target = 0))
    compileIteration(c, code, body, reg, exits)
    val _ = emit(c, code, IJump(target = head))
    code[head] = orderedSplit(lazy, head + 1, code.count)
  } else {
    val splits: List[Int] = newList()
    while i < max and c.error.length == 0 {
      splits.add(emit(c, code, IJump(target = 0)))
      compileIteration(c, code, body, reg, exits)
      i = i + 1
    }
    for s in splits {
      code[s] = orderedSplit(lazy, s + 1, code.count)
    }
  }
  for e in exits {
    code[e] = IProgress(reg = reg, exit = code.count)
  }
}

/// Parse and compile `pattern`; `Err` says what is wrong with it.
pub func compilePattern(pattern: in slice[Int]): Result[Program, String] {
  val groups: List[GroupInfo] = newList()
  val parser = Parser(
    pat = pattern,
    groups = groups,
    pos = 0,
    flags = Flags(ignoreCase = false, multiline = false, dotAll = false, extended = false),
    error = "",
    depth = 0
  )
  val tree = parseAlternation(parser)
  if parser.error.length == 0 and parser.pos < pattern.length {
    return Err(error = "an unmatched ')'")
  }
  if parser.error.length > 0 {
    return Err(error = parser.error)
  }
  // Unnamed groups are numbered first, in order, then named ones, as .NET does.
  val numbers: List[Int] = newList()
  var next = 1
  for g in groups {
    if g.isNamed {
      numbers.add(0)
    } else {
      numbers.add(next)
      next = next + 1
    }
  }
  val names: List[String] = newList()
  val nameNumbers: List[Int] = newList()
  var i = 0
  while i < groups.count {
    if groups[i].isNamed {
      numbers[i] = next
      names.add(groups[i].name)
      nameNumbers.add(next)
      next = next + 1
    }
    i = i + 1
  }
  val programs: List[List[Inst]] = newList()
  val compiler = Compiler(
    programs = programs,
    numbers = numbers,
    groups = groups,
    groupCount = next - 1,
    registers = 0,
    instructions = 0,
    error = ""
  )
  val _ = compileSub(compiler, tree)
  if compiler.error.length > 0 {
    return Err(error = compiler.error)
  }
  Ok(
    value = Program(
      programs = programs,
      groupCount = next - 1,
      registers = compiler.registers,
      names = names,
      numbers = nameNumbers
    )
  )
}

// ── Matcher ────────────────────────────────────────────────────────────────
union Backtrack {
  case Resume(pc: Int, pos: Int)
  case RestoreSlot(slot: Int, prior: Int)
  case RestoreReg(reg: Int, prior: Int)
}

/// One search: the input, the capture slots and the time limit.
pub record Matcher {
  program: Program
  unicode: Unicode
  input: slice[Int]
  slots: List[Int]
  regs: List[Int]
  expired: () -> Bool
  var steps: Int
  /// Set once `expired` answers true; every match then fails.
  var timedOut: Bool
}

pub func newMatcher(program: in Program, unicode: in Unicode, input: in slice[Int], expired: in () -> Bool): Matcher {
  val slots: List[Int] = newList()
  var i = 0
  while i < (program.groupCount + 1) * 2 {
    slots.add(-1)
    i = i + 1
  }
  val regs: List[Int] = newList()
  var r = 0
  while r < program.registers {
    regs.add(-1)
    r = r + 1
  }
  Matcher(
    program = program,
    unicode = unicode,
    input = input,
    slots = slots,
    regs = regs,
    expired = expired,
    steps = 0,
    timedOut = false
  )
}

func sameChar(m: in Matcher, a: in Int, b: in Int, ignoreCase: in Bool): Bool {
  if a == b {
    return true
  }
  ignoreCase and (m.unicode.lower(a) == m.unicode.lower(b) or m.unicode.upper(a) == m.unicode.upper(b))
}

func isSpaceExtra(c: in Int): Bool {
  (c >= 9 and c <= 13) or c == 133
}

func itemHas(m: in Matcher, item: in ClassItem, c: in Int): Bool {
  match item {
    case ItemRange(lo, hi) -> c >= lo and c <= hi
    case ItemCategory(mask, spaces, negated) -> {
      val inSet = mask.and(bit(m.unicode.category(c))) != 0 or (spaces and isSpaceExtra(c))
      inSet != negated
    }
  }
}

func setHas(m: in Matcher, set: in ClassSet, c: in Int): Bool {
  var found = false
  for item in set.items {
    if itemHas(m, item, c) or (set.ignoreCase and (itemHas(m, item, m.unicode.lower(c)) or itemHas(m, item, m.unicode.upper(c)))) {
      found = true
      break
    }
  }
  found != set.negated
}

func isWordAt(m: in Matcher, pos: in Int): Bool {
  if pos < 0 or pos >= m.input.length {
    return false
  }
  val c = m.input[pos]
  wordMask().and(bit(m.unicode.category(c))) != 0 or c == 8204 or c == 8205
}

func anchorHolds(m: in Matcher, anchor: in Anchor, pos: in Int): Bool {
  val n = m.input.length
  match anchor {
    case LineStart(multiline) -> pos == 0 or (multiline and m.input[pos - 1] == 10)
    case LineEnd(multiline) -> {
      if pos == n {
        true
      } else if multiline {
        m.input[pos] == 10
      } else {
        pos == n - 1 and m.input[pos] == 10
      }
    }
    case TextStart -> pos == 0
    case TextEnd -> pos == n
    case TextEndOrFinalNewline -> pos == n or (pos == n - 1 and m.input[pos] == 10)
    case WordBoundary(negated) -> (isWordAt(m, pos - 1) != isWordAt(m, pos)) != negated
  }
}

/// The stop of a match of program `sub` starting at `start` (one that ends at `mustEnd` when that is not -1),
/// or -1.  Captures made on the way to a match remain in the slots.
func run(m: in Matcher, sub: in Int, start: in Int, mustEnd: in Int): Int {
  val code = m.program.programs[sub]
  val stack: List[Backtrack] = newList()
  var pc = 0
  var pos = start
  val n = m.input.length
  while true {
    m.steps = m.steps + 1
    if m.steps >= 4096 {
      m.steps = 0
      if m.expired() {
        m.timedOut = true
      }
    }
    if m.timedOut {
      return -1
    }
    var ok = true
    match code[pc] {
      case IChar(value, ignoreCase) -> {
        if pos < n and sameChar(m, m.input[pos], value, ignoreCase) {
          pos = pos + 1
          pc = pc + 1
        } else {
          ok = false
        }
      }
      case IAny(dotAll) -> {
        if pos < n and (dotAll or m.input[pos] != 10) {
          pos = pos + 1
          pc = pc + 1
        } else {
          ok = false
        }
      }
      case ISet(set) -> {
        if pos < n and setHas(m, set, m.input[pos]) {
          pos = pos + 1
          pc = pc + 1
        } else {
          ok = false
        }
      }
      case ISplit(first, second) -> {
        stack.add(Resume(pc = second, pos = pos))
        pc = first
      }
      case IJump(target) -> {
        pc = target
      }
      case ISave(slot) -> {
        stack.add(RestoreSlot(slot = slot, prior = m.slots[slot]))
        m.slots[slot] = pos
        pc = pc + 1
      }
      case IAssert(anchor) -> {
        if anchorHolds(m, anchor, pos) {
          pc = pc + 1
        } else {
          ok = false
        }
      }
      case ILook(look, ahead, negated) -> {
        val before = slotsCopy(m)
        var found = false
        if ahead {
          found = run(m, look, pos, -1) >= 0
        } else {
          var from = pos
          while from >= 0 and not found and not m.timedOut {
            found = run(m, look, from, pos) >= 0
            from = from - 1
          }
        }
        if negated {
          slotsReset(m, before)
          ok = not found
        } else {
          ok = found
          if found {
            keepSlotChanges(m, before, stack)
          }
        }
        if ok {
          pc = pc + 1
        }
      }
      case IAtomic(atomic) -> {
        val before = slotsCopy(m)
        val stop = run(m, atomic, pos, -1)
        if stop >= 0 {
          keepSlotChanges(m, before, stack)
          pos = stop
          pc = pc + 1
        } else {
          ok = false
        }
      }
      case IBack(group, ignoreCase) -> {
        val from = m.slots[group * 2]
        val to = m.slots[group * 2 + 1]
        if from < 0 or to < 0 or pos + (to - from) > n {
          ok = false
        } else {
          var k = 0
          while ok and k < to - from {
            ok = sameChar(m, m.input[from + k], m.input[pos + k], ignoreCase)
            k = k + 1
          }
          if ok {
            pos = pos + (to - from)
            pc = pc + 1
          }
        }
      }
      case IMark(reg) -> {
        stack.add(RestoreReg(reg = reg, prior = m.regs[reg]))
        m.regs[reg] = pos
        pc = pc + 1
      }
      case IProgress(reg, exit) -> {
        if m.regs[reg] == pos {
          pc = exit
        } else {
          pc = pc + 1
        }
      }
      case IMatch -> {
        if mustEnd < 0 or pos == mustEnd {
          return pos
        }
        ok = false
      }
    }
    if not ok {
      var resumed = false
      while stack.count > 0 and not resumed {
        val top = stack[stack.count - 1]
        stack.removeAt(stack.count - 1)
        match top {
          case Resume(toPc, toPos) -> {
            pc = toPc
            pos = toPos
            resumed = true
          }
          case RestoreSlot(slot, prior) -> {
            m.slots[slot] = prior
          }
          case RestoreReg(reg, prior) -> {
            m.regs[reg] = prior
          }
        }
      }
      if not resumed {
        return -1
      }
    }
  }
  -1
}

func slotsCopy(m: in Matcher): List[Int] {
  val copy: List[Int] = newList()
  for s in m.slots {
    copy.add(s)
  }
  copy
}

func slotsReset(m: in Matcher, saved: in List[Int]): Unit {
  var i = 0
  while i < saved.count {
    m.slots[i] = saved[i]
    i = i + 1
  }
}

/// Keep the captures a lookaround or atomic group made, undone if the caller backtracks past it.
func keepSlotChanges(m: in Matcher, before: in List[Int], stack: in List[Backtrack]): Unit {
  var i = 0
  while i < before.count {
    if m.slots[i] != before[i] {
      stack.add(RestoreSlot(slot = i, prior = before[i]))
    }
    i = i + 1
  }
}

/// Find the first match at or after `from`; on success slots 0 and 1 hold its bounds.
pub func search(m: in Matcher, from: in Int): Bool {
  var start = from
  while start <= m.input.length and not m.timedOut {
    var i = 0
    while i < m.slots.count {
      m.slots[i] = -1
      i = i + 1
    }
    val stop = run(m, 0, start, -1)
    if stop >= 0 {
      m.slots[0] = start
      m.slots[1] = stop
      return true
    }
    start = start + 1
  }
  false
}

// ── Replacement ────────────────────────────────────────────────────────────
func addRange(acc: in List[Int], input: in slice[Int], from: in Int, to: in Int): Unit {
  var i = from
  while i < to {
    acc.add(input[i])
    i = i + 1
  }
}

func addGroupText(m: in Matcher, acc: in List[Int], group: in Int): Unit {
  val from = m.slots[group * 2]
  val to = m.slots[group * 2 + 1]
  if from >= 0 and to >= 0 {
    addRange(acc, m.input, from, to)
  }
}

func nameNumber(program: in Program, name: in String): Int {
  var i = 0
  while i < program.names.count {
    if program.names[i] == name {
      return program.numbers[i]
    }
    i = i + 1
  }
  -1
}

/// The `${name}` or `${n}` reference at `at` (just after the `{`): the group and the index after the `}`.
func bracedReference(m: in Matcher, template: in slice[Int], at: in Int): (Int, Int) {
  var i = at
  var name = ""
  var number = 0
  var digits = true
  while i < template.length and isNameCp(template[i]) {
    if not isDigitCp(template[i]) {
      digits = false
    } else if number <= 100000 {
      number = number * 10 + (template[i] - 48)
    }
    name = name + template[i].toChar().toString()
    i = i + 1
  }
  if i >= template.length or template[i] != cp('}') or name.length == 0 {
    return (-1, at)
  }
  val group = if digits { number } else { nameNumber(m.program, name) }
  if group < 0 or group > m.program.groupCount {
    (-1, at)
  } else {
    (group, i + 1)
  }
}

/// Expand one replacement template for the match in `m`'s slots.
func expand(m: in Matcher, template: in slice[Int], acc: in List[Int]): Unit {
  var i = 0
  while i < template.length {
    val c = template[i]
    if c != cp('$') or i + 1 >= template.length {
      acc.add(c)
      i = i + 1
      continue
    }
    val next = template[i + 1]
    if next == cp('$') {
      acc.add(cp('$'))
      i = i + 2
    } else if next == cp('&') {
      addGroupText(m, acc, 0)
      i = i + 2
    } else if next == cp('`') {
      addRange(acc, m.input, 0, m.slots[0])
      i = i + 2
    } else if next == cp('\'') {
      addRange(acc, m.input, m.slots[1], m.input.length)
      i = i + 2
    } else if next == cp('+') {
      addGroupText(m, acc, m.program.groupCount)
      i = i + 2
    } else if next == cp('_') {
      addRange(acc, m.input, 0, m.input.length)
      i = i + 2
    } else if isDigitCp(next) {
      var j = i + 1
      var number = 0
      while j < template.length and isDigitCp(template[j]) {
        if number <= 100000 {
          number = number * 10 + (template[j] - 48)
        }
        j = j + 1
      }
      if number <= m.program.groupCount {
        addGroupText(m, acc, number)
        i = j
      } else {
        acc.add(c)
        i = i + 1
      }
    } else if next == cp('{') {
      val (group, after) = bracedReference(m, template, i + 2)
      if group >= 0 {
        addGroupText(m, acc, group)
        i = after
      } else {
        acc.add(c)
        i = i + 1
      }
    } else {
      acc.add(c)
      i = i + 1
    }
  }
}

/// The input with every non-overlapping match replaced by the expansion of `template`.
pub func replaceAll(m: in Matcher, template: in slice[Int]): List[Int] {
  val acc: List[Int] = newList()
  var copied = 0
  var from = 0
  while from <= m.input.length and search(m, from) {
    val start = m.slots[0]
    val stop = m.slots[1]
    addRange(acc, m.input, copied, start)
    expand(m, template, acc)
    copied = stop
    // An empty match moves the search on by one; a longer one resumes where it ended.
    from = if stop == start { stop + 1 } else { stop }
  }
  addRange(acc, m.input, copied, m.input.length)
  acc
}

# D1501 — A newline ends a statement; only a line starting with `.` continues it (#9376)

**Status:** shipped

docs/01 1.6 says statements end at newlines, but inside braces the lexer inserts no STMT_END at all (a brace counts as a bracket, as docs/grammar.ebnf 1.7 says), so statement boundaries were found by parser adjacency and only postfix `(` and `[` were line-gated. A line that began with an operator therefore continued the previous one: `chk(x)` then `-1` was `chk(x) - 1` (#9376).

**Decision (owner ruling).** A line that begins with `.` continues the previous expression (a member chain; the stdlib builder chains and docs/61 use it). A line that begins with `-` is a new statement (a unary negation). A line that begins with any other binary-only operator (`+ * / % == != < <= > >= ?? .. ..= ..< and or xor`) cannot start a statement and is **P0350**, saying to move the operator to the end of the previous line. Inside parentheses and brackets newlines stay continuations, and a trailing operator continues on every line; this applies at every brace nesting level and in string holes.

**Implementation.** A pass over the token list at the end of `Lyric.Lexer.lexFile` (`markLineStartOperators`) tracks paren and bracket depth per brace and acts on the first token of a line that follows a token able to end a statement: `-` gets a synthesised STMT_END (carrying the line's trivia, as the lexer's own do), a binary-only operator gets P0350 and parses as a continuation so one error is reported. The formatter and CST see the same tokens. No `.l` file, book block or example relied on a leading operator; the one leading-`.` chain in the repository (`http_tls_client_tests.l`) is unchanged.

Rejected: gating `.` as well, which would break member chains and the repository's builder style.

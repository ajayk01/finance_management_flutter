/// Lexer for MySQL SQL text: single queries and whole `.sql` dump files.
library;

enum TokenType { word, quotedId, string, number, hex, param, punct }

class Token {
  const Token(this.type, this.text, this.start);

  final TokenType type;

  /// Unquoted / unescaped text; hex digits for [TokenType.hex].
  final String text;

  /// Offset in the source.
  final int start;

  String get upper => text.toUpperCase();
  bool isWord(String keyword) =>
      type == TokenType.word && upper == keyword.toUpperCase();
  bool isPunct(String p) => type == TokenType.punct && text == p;
  bool get isIdentifier =>
      type == TokenType.word || type == TokenType.quotedId;

  /// The token as SQLite source.
  String get sql => switch (type) {
        TokenType.quotedId => quoteId(text),
        TokenType.string => quoteString(text),
        TokenType.hex => "x'$text'",
        TokenType.param => ':$text',
        _ => text,
      };

  @override
  String toString() => sql;
}

String quoteId(String name) => '`${name.replaceAll('`', '``')}`';

String quoteString(String value) {
  // SQLite stops reading SQL text at a NUL character.
  if (value.contains('\x00')) {
    final parts = value
        .split('\x00')
        .map((part) => "'${part.replaceAll("'", "''")}'")
        .join(' || char(0) || ');
    return '($parts)';
  }
  return "'${value.replaceAll("'", "''")}'";
}

/// One statement of a script.
class SqlStatement {
  const SqlStatement(this.tokens, this.source, this.end);

  final List<Token> tokens;
  final String source;
  final int end;

  /// The original text from [token] (default: the first) to the end.
  String rawFrom([Token? token]) =>
      source.substring((token ?? tokens.first).start, end).trim();
}

class SqlSyntaxException implements Exception {
  const SqlSyntaxException(this.message);
  final String message;
  @override
  String toString() => message;
}

List<Token> tokenize(String sql) => [
      for (final statement in splitStatements(sql, split: false))
        ...statement.tokens,
    ];

final _wordChar = RegExp(r'[A-Za-z0-9_$\u0080-\uffff]');
final _space = RegExp(r'\s');
final _number = RegExp(r'(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?');
final _hexNumber = RegExp(r'0[xX]([0-9A-Fa-f]+)(?![A-Za-z0-9_$])');
final _delimiter = RegExp(r'DELIMITER[ \t]+(\S+)[^\n]*', caseSensitive: false);
final _versionComment = RegExp(r'/\*!\d*');
const _operators = ['<=>', '<=', '>=', '<>', '!=', ':=', '&&', '||'];

/// Splits a script into statements, honouring `DELIMITER` lines, comments and
/// `/*!40101 ... */` version comments (whose content is executed by MySQL).
Iterable<SqlStatement> splitStatements(String source,
    {bool split = true}) sync* {
  var delimiter = ';';
  var tokens = <Token>[];
  var i = 0;
  var inVersionComment = false;
  var lineStart = true;

  bool at(String text) => source.startsWith(text, i);

  while (i < source.length) {
    final ch = source[i];
    if (ch == '\n') lineStart = true;
    if (_space.hasMatch(ch) || ch == '\uFEFF') {
      i++;
      continue;
    }
    if (split && lineStart && tokens.isEmpty) {
      final match = _delimiter.matchAsPrefix(source, i);
      if (match != null) {
        delimiter = match.group(1)!;
        i = match.end;
        continue;
      }
    }
    lineStart = false;

    if (at('#') ||
        (at('--') &&
            (i + 2 >= source.length || _space.hasMatch(source[i + 2])))) {
      final end = source.indexOf('\n', i);
      i = end == -1 ? source.length : end;
      continue;
    }
    if (at('/*')) {
      final version = _versionComment.matchAsPrefix(source, i);
      if (version != null) {
        inVersionComment = true;
        i = version.end;
        continue;
      }
      final end = source.indexOf('*/', i + 2);
      if (end == -1) throw const SqlSyntaxException('Unterminated comment.');
      i = end + 2;
      continue;
    }
    if (inVersionComment && at('*/')) {
      inVersionComment = false;
      i += 2;
      continue;
    }
    if (split && at(delimiter)) {
      if (tokens.isNotEmpty) yield SqlStatement(tokens, source, i);
      tokens = [];
      i += delimiter.length;
      continue;
    }

    final start = i;
    if (ch == "'" || ch == '"' || ch == '`') {
      final (text, end) = _readQuoted(source, i);
      i = end;
      if (ch == '`') {
        tokens.add(Token(TokenType.quotedId, text, start));
        continue;
      }
      // b'0' / x'ff' literals and _utf8mb4'..' / _binary '..' introducers.
      final previous = tokens.isEmpty ? null : tokens.last;
      if (previous != null && previous.type == TokenType.word) {
        final adjacent = previous.start + previous.text.length == start;
        if (adjacent && previous.upper == 'B') {
          tokens.last = Token(TokenType.number,
              '${int.parse(text.isEmpty ? '0' : text, radix: 2)}', previous.start);
          continue;
        }
        if (adjacent && previous.upper == 'X') {
          tokens.last = Token(TokenType.hex, text, previous.start);
          continue;
        }
        if (previous.text.startsWith('_')) tokens.removeLast();
      }
      tokens.add(Token(TokenType.string, text, start));
      continue;
    }

    final hex = _hexNumber.matchAsPrefix(source, i);
    if (hex != null) {
      i = hex.end;
      final digits = hex.group(1)!;
      tokens.add(Token(
          TokenType.hex, digits.length.isOdd ? '0$digits' : digits, start));
      continue;
    }
    final afterDot = tokens.isNotEmpty &&
        tokens.last.isPunct('.') &&
        tokens.last.start == i - 1;
    final number = afterDot ? null : _number.matchAsPrefix(source, i);
    if (number != null &&
        (number.end == source.length ||
            !_wordChar.hasMatch(source[number.end]))) {
      i = number.end;
      tokens.add(Token(TokenType.number, number.group(0)!, start));
      continue;
    }
    if (_wordChar.hasMatch(ch)) {
      while (i < source.length && _wordChar.hasMatch(source[i])) {
        i++;
      }
      tokens.add(Token(TokenType.word, source.substring(start, i), start));
      continue;
    }
    if (ch == ':' &&
        i + 1 < source.length &&
        RegExp(r'\w').hasMatch(source[i + 1])) {
      i++;
      while (i < source.length && RegExp(r'\w').hasMatch(source[i])) {
        i++;
      }
      tokens.add(Token(TokenType.param, source.substring(start + 1, i), start));
      continue;
    }
    final operator = _operators.where(at).firstOrNull ?? ch;
    i += operator.length;
    tokens.add(Token(TokenType.punct, operator, start));
  }
  if (tokens.isNotEmpty) yield SqlStatement(tokens, source, source.length);
}

(String, int) _readQuoted(String source, int start) {
  final quote = source[start];
  final buffer = StringBuffer();
  var i = start + 1;
  var runStart = i;
  while (i < source.length) {
    final ch = source[i];
    if (ch == quote) {
      buffer.write(source.substring(runStart, i));
      if (i + 1 < source.length && source[i + 1] == quote) {
        buffer.write(quote);
        i += 2;
        runStart = i;
        continue;
      }
      return (buffer.toString(), i + 1);
    }
    if (ch == r'\' && quote != '`' && i + 1 < source.length) {
      buffer.write(source.substring(runStart, i));
      final next = source[i + 1];
      buffer.write(switch (next) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        'b' => '\b',
        '0' => '\x00',
        'Z' => '\x1a',
        // LIKE wildcards keep their backslash.
        '%' || '_' => '\\$next',
        _ => next,
      });
      i += 2;
      runStart = i;
      continue;
    }
    i++;
  }
  throw const SqlSyntaxException(
      'Unterminated string: the SQL file looks truncated.');
}

/// Index of the `)` matching the `(` at [open].
int matchingParen(List<Token> tokens, int open) {
  var depth = 0;
  for (var i = open; i < tokens.length; i++) {
    if (tokens[i].isPunct('(')) depth++;
    if (tokens[i].isPunct(')') && --depth == 0) return i;
  }
  throw const SqlSyntaxException('Unbalanced parentheses in SQL.');
}

/// Splits on top-level commas.
List<List<Token>> splitCommas(List<Token> tokens) {
  if (tokens.isEmpty) return [];
  final parts = <List<Token>>[[]];
  var depth = 0;
  for (final token in tokens) {
    if (token.isPunct('(')) depth++;
    if (token.isPunct(')')) depth--;
    if (depth == 0 && token.isPunct(',')) {
      parts.add([]);
    } else {
      parts.last.add(token);
    }
  }
  return parts;
}

/// Index of the first top-level [keyword] at or after [from], or -1.
int findKeyword(List<Token> tokens, String keyword, [int from = 0]) {
  var depth = 0;
  for (var i = from; i < tokens.length; i++) {
    if (tokens[i].isPunct('(')) depth++;
    if (tokens[i].isPunct(')')) depth--;
    if (depth == 0 && tokens[i].isWord(keyword)) return i;
  }
  return -1;
}

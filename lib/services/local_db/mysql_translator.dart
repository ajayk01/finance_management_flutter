/// Translates the MySQL dialect used by the app's queries and by the triggers
/// in its backups to SQLite. Anything it cannot translate faithfully throws
/// [SqlSyntaxException] rather than running with a different meaning.
library;

import 'sql_tokens.dart';
import 'table_schema.dart';

enum StatementKind { read, write, begin, commit, rollback }

class TranslatedStatement {
  const TranslatedStatement(this.kind, this.sql,
      {this.params = const {}, this.insertTable, this.insertColumns});
  final StatementKind kind;
  final String sql;

  /// Names of the `:params` used by the statement.
  final Set<String> params;

  /// For inserts, to work out LAST_INSERT_ID().
  final TableSchema? insertTable;
  final List<String>? insertColumns;
}

const triggerVariablesTable = '_local_trigger_vars';

class MysqlTranslator {
  MysqlTranslator(this.tables, {this.lastInsertId = 0});

  /// Table schemas by lower-case name.
  final Map<String, TableSchema> tables;
  final int lastInsertId;

  TranslatedStatement translate(String sql) {
    var tokens = tokenize(sql);
    while (tokens.isNotEmpty && tokens.last.isPunct(';')) {
      tokens = tokens.sublist(0, tokens.length - 1);
    }
    if (tokens.isEmpty) throw const SqlSyntaxException('Empty SQL statement.');
    final params = {
      for (final t in tokens)
        if (t.type == TokenType.param) t.text,
    };
    TranslatedStatement result(StatementKind kind, String sql) =>
        TranslatedStatement(kind, sql, params: params);

    switch (tokens.first.upper) {
      case 'START' || 'BEGIN':
        return result(StatementKind.begin, 'BEGIN IMMEDIATE');
      case 'COMMIT':
        return result(StatementKind.commit, 'COMMIT');
      case 'ROLLBACK':
        return result(StatementKind.rollback, 'ROLLBACK');
      case 'SELECT' || 'WITH' || '(':
        return result(StatementKind.read,
            _Expression(lastInsertId: lastInsertId).render(tokens));
      case 'INSERT' || 'REPLACE':
        final insert = _InsertParts(tokens);
        return TranslatedStatement(
          StatementKind.write,
          _insert(insert, _Expression(lastInsertId: lastInsertId)),
          params: params,
          insertTable: _table(insert.table),
          insertColumns: insert.columns,
        );
      case 'UPDATE' || 'DELETE':
        return result(StatementKind.write,
            write(tokens, _Expression(lastInsertId: lastInsertId)));
      default:
        throw SqlSyntaxException(
            '${tokens.first.upper} statements are not supported on the '
            'device database.');
    }
  }

  /// A standalone MySQL expression as SQLite SQL.
  static String expression(List<Token> tokens) => _Expression().render(tokens);

  /// Applies the rounding MySQL does when storing [sql] into [column].
  static String coerce(String sql, ColumnSchema? column) {
    if (column == null || sql == 'NULL') return sql;
    // Doubles hold most decimals slightly off: 0.205 is just below the half
    // that MySQL's exact DECIMAL rounds up. The nudge is larger than that
    // error and far smaller than a cent. Integers need no rounding.
    String round(int scale) => 'ROUND(($sql) * (1 + 1e-14), $scale)';
    return switch (column.kind) {
      _ when int.tryParse(sql) != null => sql,
      ColumnKind.integer =>
        "IIF(typeof($sql) = 'integer', $sql, CAST(${round(0)} AS INTEGER))",
      ColumnKind.decimal =>
        "IIF(typeof($sql) = 'integer', $sql, ${round(column.scale)})",
      _ => sql,
    };
  }

  TableSchema? _table(String name) => tables[name.toLowerCase()];

  /// An INSERT, UPDATE, DELETE or REPLACE. With [condition] it only has an
  /// effect when that SQL is true (used for IF blocks in triggers).
  String write(List<Token> tokens, Object expression, {String? condition}) {
    final render = expression as _Expression;
    switch (tokens.first.upper) {
      case 'INSERT' || 'REPLACE':
        return _insert(_InsertParts(tokens), render, condition: condition);
      case 'UPDATE':
        return _update(tokens, render, condition);
      case 'DELETE':
        if (tokens.length < 3 ||
            !tokens[1].isWord('FROM') ||
            findKeyword(tokens, 'LIMIT') != -1) {
          throw const SqlSyntaxException('Unsupported DELETE statement.');
        }
        final where = findKeyword(tokens, 'WHERE');
        final target = tokens.sublist(2, where == -1 ? null : where);
        if (target.length != 1) {
          throw const SqlSyntaxException(
              'DELETE from several tables is not supported.');
        }
        return 'DELETE FROM ${target.single.sql}'
            '${_where(tokens, where, render, condition)}';
      default:
        throw SqlSyntaxException(
            'Unsupported statement: ${tokens.first.upper}.');
    }
  }

  static String _where(List<Token> tokens, int where, _Expression render,
      String? condition) {
    final parts = [
      if (where != -1) '(${render.render(tokens.sublist(where + 1))})',
      if (condition != null) '($condition)',
    ];
    return parts.isEmpty ? '' : ' WHERE ${parts.join(' AND ')}';
  }

  String _update(List<Token> tokens, _Expression render, String? condition) {
    final set = findKeyword(tokens, 'SET');
    if (set == -1) throw const SqlSyntaxException('UPDATE without SET.');
    final target =
        tokens.sublist(1, set).where((t) => !t.isWord('AS')).toList();
    if (target.isEmpty ||
        target.length > 2 ||
        target.any((t) => !t.isIdentifier) ||
        findKeyword(tokens, 'LIMIT') != -1) {
      throw const SqlSyntaxException(
          'Only single-table UPDATE statements are supported.');
    }
    if (target.length == 2) {
      // SQLite allows no alias here inside triggers: use the table's name.
      final alias = target.last.text.toLowerCase();
      tokens = [
        for (final (i, t) in tokens.indexed)
          if (i > set &&
              t.isIdentifier &&
              t.text.toLowerCase() == alias &&
              i + 1 < tokens.length &&
              tokens[i + 1].isPunct('.'))
            target.first
          else
            t,
      ];
    }
    final table = _table(target.first.text);
    final names = {for (final t in target) t.text.toLowerCase()};
    final where = findKeyword(tokens, 'WHERE', set);
    final assignments = _assignments(
        tokens.sublist(set + 1, where == -1 ? null : where), table, names,
        render);
    return 'UPDATE ${target.first.sql} '
        'SET $assignments${_where(tokens, where, render, condition)}';
  }

  /// `COL = expr, ...` with MySQL's left-to-right evaluation: a later
  /// expression sees the values assigned before it.
  String _assignments(List<Token> tokens, TableSchema? table,
      Set<String> targetNames, _Expression render) {
    final assigned = <String, List<Token>>{};
    final result = <String>[];
    for (final part in splitCommas(tokens)) {
      final equals = part.indexWhere((t) => t.isPunct('='));
      if (equals < 1) throw const SqlSyntaxException('Invalid SET clause.');
      final column = part[equals - 1];
      final value =
          _substitute(part.sublist(equals + 1), assigned, targetNames);
      final schema = table?.column(column.text);
      result.add('${column.sql} = ${coerce(render.render(value), schema)}');
      assigned[column.text.toLowerCase()] = value;
    }
    for (final column in table?.columns ?? const <ColumnSchema>[]) {
      if (column.updatesToNow &&
          !assigned.containsKey(column.name.toLowerCase())) {
        result.add('${quoteId(column.name)} = CURRENT_TIMESTAMP');
      }
    }
    return result.join(', ');
  }

  static List<Token> _substitute(List<Token> tokens,
      Map<String, List<Token>> assigned, Set<String> targetNames) {
    if (assigned.isEmpty) return tokens;
    final result = <Token>[];
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final next = i + 1 < tokens.length ? tokens[i + 1] : null;
      // A subquery's columns belong to its own tables; VALUES(COL) is the
      // inserted value.
      if ((token.isPunct('(') && next != null && next.isWord('SELECT')) ||
          (token.isWord('VALUES') && next != null && next.isPunct('('))) {
        final close = matchingParen(tokens, token.isPunct('(') ? i : i + 1);
        result.addAll(tokens.sublist(i, close + 1));
        i = close;
        continue;
      }
      final value =
          token.isIdentifier && !(next?.isPunct('(') ?? false)
              ? assigned[token.text.toLowerCase()]
              : null;
      final qualified = i > 0 && tokens[i - 1].isPunct('.');
      if (value == null ||
          (next?.isPunct('.') ?? false) ||
          (qualified &&
              !targetNames.contains(tokens[i - 2].text.toLowerCase()))) {
        result.add(token);
        continue;
      }
      if (qualified) result.removeRange(result.length - 2, result.length);
      result
        ..add(Token(TokenType.punct, '(', token.start))
        ..addAll(value)
        ..add(Token(TokenType.punct, ')', token.start));
    }
    return result;
  }

  String _insert(_InsertParts insert, _Expression render,
      {String? condition}) {
    final table = _table(insert.table);
    final columns = insert.columns ??
        table?.columns.map((c) => c.name).toList() ??
        const <String>[];
    ColumnSchema? columnAt(int i) =>
        i < columns.length ? table?.column(columns[i]) : null;

    final String source;
    if (insert.rows case final rows?) {
      final rendered = [
        for (final row in rows)
          [
            for (final (i, value) in row.indexed)
              value.length == 1 && value.single.isWord('DEFAULT')
                  ? (columnAt(i)?.defaultSql ?? 'NULL')
                  : coerce(render.render(value), columnAt(i)),
          ].join(', '),
      ];
      source = condition == null
          ? 'VALUES ${rendered.map((r) => '($r)').join(', ')}'
          : rendered
              .map((r) => 'SELECT $r WHERE $condition')
              .join(' UNION ALL ');
    } else {
      // WHERE keeps SQLite from reading ON CONFLICT as a join condition.
      final items = [
        for (var i = 0; i < columns.length; i++) 'c$i',
      ];
      source = 'SELECT ${[
        for (final (i, item) in items.indexed) coerce(item, columnAt(i))
      ].join(', ')} FROM (WITH src(${items.join(', ')}) AS '
          '(${render.render(insert.select!)}) SELECT * FROM src) '
          'WHERE ${condition ?? 'true'}';
    }

    final columnList = insert.columns == null
        ? ''
        : ' (${insert.columns!.map(quoteId).join(', ')})';
    final upsert = insert.onDuplicate == null
        ? ''
        : ' ON CONFLICT DO UPDATE SET ${_assignments(insert.onDuplicate!, table, {
                insert.table.toLowerCase()
              }, render.withInsertedValues())}';
    return '${insert.verb} INTO ${quoteId(insert.table)}$columnList '
        '$source$upsert';
  }

  /// SQLite `CREATE TRIGGER` for a MySQL one.
  String trigger(List<Token> tokens) => _TriggerCompiler(this, tokens).compile();
}

class _InsertParts {
  _InsertParts(List<Token> tokens) {
    var i = 1;
    verb = tokens.first.isWord('REPLACE') ? 'INSERT OR REPLACE' : 'INSERT';
    while (i < tokens.length &&
        tokens[i].type == TokenType.word &&
        const {'IGNORE', 'INTO', 'LOW_PRIORITY', 'DELAYED'}
            .contains(tokens[i].upper)) {
      if (tokens[i].isWord('IGNORE')) verb = 'INSERT OR IGNORE';
      i++;
    }
    table = tokens[i++].text;
    if (i < tokens.length && tokens[i].isPunct('(')) {
      final close = matchingParen(tokens, i);
      columns = [
        for (final c in splitCommas(tokens.sublist(i + 1, close))) c.last.text,
      ];
      i = close + 1;
    }
    var end = findKeyword(tokens, 'DUPLICATE', i);
    if (end != -1) {
      onDuplicate = tokens.sublist(end + 3); // DUPLICATE KEY UPDATE
      end--; // ON
    } else {
      end = tokens.length;
    }
    if (i < end && (tokens[i].isWord('VALUES') || tokens[i].isWord('VALUE'))) {
      rows = [
        for (final row in splitCommas(tokens.sublist(i + 1, end)))
          if (row.isNotEmpty &&
              row.first.isPunct('(') &&
              matchingParen(row, 0) == row.length - 1)
            splitCommas(row.sublist(1, row.length - 1))
          else
            throw const SqlSyntaxException('Unsupported INSERT values.'),
      ];
    } else if (i < end &&
        (tokens[i].isWord('SELECT') || tokens[i].isWord('WITH'))) {
      if (columns == null) {
        throw const SqlSyntaxException(
            'INSERT ... SELECT needs a column list.');
      }
      select = tokens.sublist(i, end);
    } else {
      throw const SqlSyntaxException('Unsupported INSERT statement.');
    }
  }

  late String verb;
  late String table;
  List<String>? columns;
  List<List<List<Token>>>? rows;
  List<Token>? select;
  List<Token>? onDuplicate;
}

class _Expression {
  _Expression({
    this.lastInsertId,
    this.variables = const {},
    this.insertedValues = false,
  });

  /// Null where LAST_INSERT_ID() has no fixed value (triggers, schema).
  final int? lastInsertId;

  /// Trigger variables: lower-case name -> SQL reading it.
  final Map<String, String> variables;

  /// Whether VALUES(COL) means the row being inserted.
  final bool insertedValues;

  _Expression withInsertedValues() => _Expression(
      lastInsertId: lastInsertId, variables: variables, insertedValues: true);

  static Never _unsupported(String what) => throw SqlSyntaxException(
      '$what is not supported on the device database.');

  String render(List<Token> tokens) {
    final out = <String>[];
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final next = i + 1 < tokens.length ? tokens[i + 1] : null;
      final afterDot = i > 0 && tokens[i - 1].isPunct('.');

      if (token.type == TokenType.punct) {
        out.add(switch (token.text) {
          // MySQL's / never truncates integers.
          '/' => '* 1.0 /',
          '&&' => 'AND',
          '||' => 'OR',
          '<=>' => 'IS',
          '!' => 'NOT',
          '@' || ':=' => _unsupported('A user variable (@name)'),
          _ => token.text,
        });
        continue;
      }
      if (token.isIdentifier &&
          !afterDot &&
          !(next?.isPunct('.') ?? false) &&
          !(next?.isPunct('(') ?? false)) {
        final variable = variables[token.text.toLowerCase()];
        if (variable != null) {
          out.add(variable);
          continue;
        }
      }
      if (token.type != TokenType.word || afterDot) {
        out.add(token.sql);
        continue;
      }

      if (next != null && next.isPunct('(')) {
        final close = matchingParen(tokens, i + 1);
        final arguments = splitCommas(tokens.sublist(i + 2, close));
        final call = _call(token.upper, arguments);
        if (call != null) {
          out.add(call);
          i = close;
          continue;
        }
      }

      switch (token.upper) {
        // SQLite runs one writer at a time, so rows need no locks.
        case 'FOR' when next != null && next.isWord('UPDATE'):
          i++;
        case 'FROM' when next != null && next.isWord('DUAL'):
          i++;
        case 'MOD' when i > 0 && !(next?.isPunct(',') ?? true):
          out.add('%');
        case 'CURRENT_DATE':
          out.add("date('now')");
        case 'LOCK' when next != null && next.isWord('IN'):
          i += 3;
        case 'DIV' ||
              'XOR' ||
              'REGEXP' ||
              'RLIKE' ||
              'STRAIGHT_JOIN' ||
              'SEPARATOR' ||
              'INTERVAL' ||
              'ROLLUP':
          _unsupported(token.upper);
        default:
          out.add(token.text);
      }
    }
    return out.join(' ');
  }

  /// SQL for a MySQL function call, or null if SQLite has the same function.
  String? _call(String name, List<List<Token>> args) {
    String arg(int i) => render(args[i]);
    switch (name) {
      case 'SUM':
        // DECIMAL sums are exact in MySQL; drop floating point residue.
        return 'ROUND(SUM(${arg(0)}), 6)';
      case 'CONCAT':
        return '(${args.map((a) => '(${render(a)})').join(' || ')})';
      case 'IF':
        return 'IIF(${args.map(render).join(', ')})';
      case 'GREATEST':
        return 'MAX(${args.map(render).join(', ')})';
      case 'LEAST':
        return 'MIN(${args.map(render).join(', ')})';
      case 'MOD' when args.length == 2:
        return 'MOD(${arg(0)}, ${arg(1)})';
      case 'LEFT' when args.length == 2:
        return 'substr(${arg(0)}, 1, ${arg(1)})';
      case 'RIGHT' when args.length == 2:
        return 'substr(${arg(0)}, -(${arg(1)}))';
      // Dates are UTC, like the queries' "+ 330 minutes" for IST expects.
      case 'FROM_UNIXTIME' when args.length == 1:
        return "datetime(${arg(0)}, 'unixepoch')";
      case 'UNIX_TIMESTAMP':
        return args.isEmpty ? 'unixepoch()' : 'unixepoch(${arg(0)})';
      case 'NOW' || 'SYSDATE' || 'UTC_TIMESTAMP' || 'CURRENT_TIMESTAMP':
        return "datetime('now')";
      case 'CURDATE' || 'CURRENT_DATE' || 'UTC_DATE':
        return "date('now')";
      case 'DATE_ADD' || 'DATE_SUB':
        return _dateAdd(args, name == 'DATE_ADD' ? '' : '-');
      case 'DATE_FORMAT':
        final format = args[1].single;
        if (format.type != TokenType.string) _unsupported('This DATE_FORMAT');
        return "strftime('${_strftimeFormat(format.text)}', ${arg(0)})";
      case 'YEAR':
        return "CAST(strftime('%Y', ${arg(0)}) AS INTEGER)";
      case 'MONTH':
        return "CAST(strftime('%m', ${arg(0)}) AS INTEGER)";
      case 'DAY' || 'DAYOFMONTH':
        return "CAST(strftime('%d', ${arg(0)}) AS INTEGER)";
      case 'CHAR_LENGTH' || 'CHARACTER_LENGTH':
        return 'length(${arg(0)})';
      case 'LAST_INSERT_ID' when args.isEmpty:
        return '${lastInsertId ?? _unsupported('LAST_INSERT_ID() here')}';
      case 'VALUES' when insertedValues:
        return 'excluded.${args.single.single.sql}';
      case 'CAST':
        return _cast(args.single);
      case 'GROUP_CONCAT' when args.length == 1 &&
            findKeyword(args.single, 'ORDER') == -1:
        return null;
      case 'GROUP_CONCAT' ||
            'DATEDIFF' ||
            'TIMESTAMPDIFF' ||
            'STR_TO_DATE' ||
            'CONVERT' ||
            'TRUNCATE' ||
            'FORMAT' ||
            'FROM_UNIXTIME' ||
            'LAST_INSERT_ID' ||
            'ROW_COUNT':
        _unsupported('$name()');
      default:
        return null;
    }
  }

  String _dateAdd(List<List<Token>> args, String sign) {
    final interval = args[1];
    if (interval.length < 3 || !interval.first.isWord('INTERVAL')) {
      _unsupported('This date arithmetic');
    }
    final unit = switch (interval.last.upper) {
      'SECOND' => 'seconds',
      'MINUTE' => 'minutes',
      'HOUR' => 'hours',
      'DAY' => 'days',
      _ => _unsupported('INTERVAL ${interval.last.upper}'),
    };
    final amount = render(interval.sublist(1, interval.length - 1));
    return "datetime(${render(args[0])}, ($sign($amount)) || ' $unit')";
  }

  static String _strftimeFormat(String format) =>
      format.replaceAllMapped(RegExp(r'%(.)|' "'"), (m) {
        final code = m.group(1);
        return switch (code) {
          null => "''",
          'Y' || 'm' || 'd' || 'H' || '%' => '%$code',
          'i' => '%M',
          's' || 'S' => '%S',
          'T' => '%H:%M:%S',
          _ => _unsupported('DATE_FORMAT %$code'),
        };
      });

  String _cast(List<Token> tokens) {
    final as = findKeyword(tokens, 'AS');
    final value = render(tokens.sublist(0, as));
    final type = tokens.sublist(as + 1);
    switch (type.first.upper) {
      case 'SIGNED' || 'UNSIGNED':
        return 'CAST(ROUND($value, 0) AS INTEGER)';
      case 'DECIMAL':
        final numbers = type.where((t) => t.type == TokenType.number).toList();
        return 'ROUND($value, ${numbers.length > 1 ? numbers[1].text : 0})';
      case 'CHAR':
        return 'CAST($value AS TEXT)';
      case 'DATE':
        return 'date($value)';
      case 'DATETIME':
        return 'datetime($value)';
      default:
        _unsupported('CAST AS ${type.first.upper}');
    }
  }
}

/// Compiles a MySQL trigger body to a flat list of SQLite statements.
///
/// SQLite triggers have no IF or variables. Both live in rows of
/// [triggerVariablesTable]: each IF branch stores whether it was taken, and
/// the statements inside it only act when that flag is 1.
class _TriggerCompiler {
  _TriggerCompiler(this._translator, this._tokens);

  final MysqlTranslator _translator;
  final List<Token> _tokens;
  final _statements = <String>[];
  final _variables = <String, String>{};
  final _variableTypes = <String, ColumnSchema>{};
  final _slots = <String>[];
  late String _name;

  String compile() {
    var i = _tokens.indexWhere((t) => t.isWord('TRIGGER')) + 1;
    if (_tokens[i].isWord('IF')) i += 3; // IF NOT EXISTS
    _name = _tokens[i].text;
    final timing = _tokens[i + 1].upper;
    final event = _tokens[i + 2].upper;
    final table = _tokens[i + 4].text;
    i += 8; // name timing event ON table FOR EACH ROW
    if (_tokens[i].isWord('FOLLOWS') || _tokens[i].isWord('PRECEDES')) i += 2;
    final body = _tokens.sublist(i);

    try {
      _block(body, null);
    } on SqlSyntaxException catch (error) {
      throw SqlSyntaxException('Trigger $_name on $table: ${error.message}');
    }
    if (_statements.isEmpty) _statements.add('SELECT 1');

    final guard = event == 'INSERT' ? '' : _cascadeGuard(table);
    return 'CREATE TRIGGER ${quoteId(_name)} $timing $event '
        'ON ${quoteId(table)} FOR EACH ROW $guard\nBEGIN\n'
        '${_slots.map((slot) => 'INSERT OR IGNORE INTO $triggerVariablesTable '
            '(name) VALUES (${quoteString(slot)});\n').join()}'
        '${_statements.map((s) => '$s;\n').join()}END';
  }

  /// MySQL does not run triggers for rows changed by a foreign key action,
  /// but SQLite does. Such a row's parent is already gone when they run.
  String _cascadeGuard(String table) {
    final keys = _translator._table(table)?.foreignKeys ?? const [];
    final conditions = [
      for (final key in keys)
        if (key.changesChildRows)
          '(${[
            for (final c in key.columns) 'OLD.${quoteId(c)} IS NULL',
            'EXISTS (SELECT 1 FROM ${quoteId(key.parent)} WHERE ${[
              for (final (i, c) in key.columns.indexed)
                '${quoteId(key.parentColumns[i])} = OLD.${quoteId(c)}',
            ].join(' AND ')})',
          ].join(' OR ')})',
    ];
    return conditions.isEmpty ? '' : 'WHEN ${conditions.join(' AND ')}';
  }

  _Expression get _render => _Expression(variables: _variables);

  String _slot(String key) {
    final slot = '$_name.$key';
    _slots.add(slot);
    return '(SELECT value FROM $triggerVariablesTable '
        'WHERE name = ${quoteString(slot)})';
  }

  void _store(String reference, String valueSql, String? condition) {
    final where = reference.substring(
        reference.indexOf('WHERE'), reference.length - 1);
    _statements.add('UPDATE $triggerVariablesTable SET value = $valueSql '
        '$where${condition == null ? '' : ' AND $condition'}');
  }

  void _block(List<Token> tokens, String? condition) {
    var i = 0;
    while (i < tokens.length) {
      final token = tokens[i];
      if (token.isPunct(';')) {
        i++;
      } else if (token.isWord('BEGIN')) {
        final end = _blockEnd(tokens, i);
        _block(tokens.sublist(i + 1, end), condition);
        i = end + 1;
      } else if (token.isWord('IF')) {
        final end = _blockEnd(tokens, i);
        _if(tokens.sublist(i, end), condition);
        i = end + 2; // END IF
      } else if (token.isWord('CASE')) {
        throw const SqlSyntaxException('CASE statements are not supported.');
      } else {
        var end = i;
        while (end < tokens.length && !tokens[end].isPunct(';')) {
          end++;
        }
        _statement(tokens.sublist(i, end), condition);
        i = end;
      }
    }
  }

  /// Index of the END closing the BEGIN / IF at [start].
  static int _blockEnd(List<Token> tokens, int start) {
    var depth = 0;
    for (var i = start; i < tokens.length; i++) {
      final token = tokens[i];
      final next = i + 1 < tokens.length ? tokens[i + 1] : null;
      if (i > start && tokens[i - 1].isPunct('.')) continue;
      final startsStatement = i == start ||
          tokens[i - 1].isPunct(';') ||
          tokens[i - 1].isWord('THEN') ||
          tokens[i - 1].isWord('ELSE') ||
          tokens[i - 1].isWord('BEGIN');
      if (token.isWord('BEGIN') ||
          token.isWord('CASE') ||
          (token.isWord('IF') && startsStatement && !_isIfCall(tokens, i))) {
        depth++;
      } else if (token.isWord('END') && --depth == 0) {
        if (tokens[start].isWord('IF') && !(next?.isWord('IF') ?? false)) {
          break;
        }
        return i;
      } else if (token.isWord('END') && (next?.isWord('IF') ?? false)) {
        i++;
      }
    }
    throw const SqlSyntaxException('Unbalanced BEGIN / IF / END.');
  }

  /// `IF(a, b, c)` in an expression such as `ELSE IF(a, b, c) END`.
  static bool _isIfCall(List<Token> tokens, int i) {
    if (i + 1 >= tokens.length || !tokens[i + 1].isPunct('(')) return false;
    final close = matchingParen(tokens, i + 1);
    return splitCommas(tokens.sublist(i + 2, close)).length == 3;
  }

  void _if(List<Token> tokens, String? outer) {
    // Branch starts: IF / ELSEIF / ELSE of this level only.
    final starts = <int>[0];
    var depth = 0;
    for (var i = 1; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.isWord('CASE') || token.isWord('BEGIN')) depth++;
      if (token.isWord('IF') &&
          (tokens[i - 1].isPunct(';') ||
              tokens[i - 1].isWord('THEN') ||
              tokens[i - 1].isWord('ELSE')) &&
          !_isIfCall(tokens, i)) {
        depth++;
      }
      if (token.isWord('END')) {
        depth--;
        if (i + 1 < tokens.length && tokens[i + 1].isWord('IF')) i++;
      }
      if (depth == 0 && (token.isWord('ELSEIF') || token.isWord('ELSE'))) {
        starts.add(i);
      }
    }
    starts.add(tokens.length);

    final branches = <(String?, List<Token>)>[];
    for (var b = 0; b < starts.length - 1; b++) {
      final branch = tokens.sublist(starts[b], starts[b + 1]);
      if (branch.first.isWord('ELSE')) {
        branches.add((null, branch.sublist(1)));
        continue;
      }
      var caseDepth = 0;
      var then = -1;
      for (var i = 1; i < branch.length && then == -1; i++) {
        if (branch[i].isWord('CASE')) caseDepth++;
        if (branch[i].isWord('END')) caseDepth--;
        if (caseDepth == 0 && branch[i].isWord('THEN')) then = i;
      }
      if (then == -1) throw const SqlSyntaxException('IF without THEN.');
      branches.add((
        _render.render(branch.sublist(1, then)),
        branch.sublist(then + 1),
      ));
    }

    // Decide the taken branch before running any: a branch's statements may
    // change what the later conditions read.
    final taken = _slot('if${_slots.length}');
    _store(taken, '-1', null);
    final cases = [
      for (final (index, (branchCondition, _)) in branches.indexed)
        if (branchCondition != null)
          'WHEN ($branchCondition) THEN $index'
        else
          'ELSE $index',
    ];
    _store(taken, 'CASE ${cases.join(' ')} END', outer);
    for (final (index, (_, body)) in branches.indexed) {
      _block(body, '$taken = $index');
    }
  }

  void _statement(List<Token> tokens, String? condition) {
    switch (tokens.first.upper) {
      case 'INSERT' || 'UPDATE' || 'DELETE' || 'REPLACE':
        _statements
            .add(_translator.write(tokens, _render, condition: condition));
      case 'DECLARE':
        _declare(tokens);
      case 'SET':
        _set(tokens.sublist(1), condition);
      case 'SELECT':
        _selectInto(tokens, condition);
      case 'SIGNAL':
        final message = tokens
            .lastWhere((t) => t.type == TokenType.string,
                orElse: () => tokens.last)
            .text;
        _statements.add('SELECT RAISE(ABORT, ${quoteString(message)})'
            '${condition == null ? '' : ' WHERE $condition'}');
      default:
        throw SqlSyntaxException(
            '${tokens.first.upper} is not supported in triggers.');
    }
  }

  void _declare(List<Token> tokens) {
    if (tokens.any((t) => t.isWord('HANDLER') || t.isWord('CURSOR'))) {
      throw const SqlSyntaxException(
          'Handlers and cursors are not supported in triggers.');
    }
    var i = 1;
    final names = <Token>[tokens[i++]];
    while (tokens[i].isPunct(',')) {
      names.add(tokens[i + 1]);
      i += 2;
    }
    final defaultAt = findKeyword(tokens, 'DEFAULT', i);
    final type = tokens.sublist(i, defaultAt == -1 ? null : defaultAt);
    for (final name in names) {
      // Parsed as a column to learn its type.
      final column = TableSchema.parse([
        name,
        Token(TokenType.punct, '(', name.start),
        name,
        ...type,
        Token(TokenType.punct, ')', name.start),
      ]).columns.single;
      final value = defaultAt == -1
          ? 'NULL'
          : _render.render(tokens.sublist(defaultAt + 1));
      final reference = _slot(name.text);
      _variables[name.text.toLowerCase()] = reference;
      _variableTypes[name.text.toLowerCase()] = column;
      _store(reference, MysqlTranslator.coerce(value, column), null);
    }
  }

  void _assign(Token name, String value, String? condition) {
    final reference = _variables[name.text.toLowerCase()];
    if (reference == null) {
      throw SqlSyntaxException('Unknown variable ${name.text}.');
    }
    _store(
        reference,
        MysqlTranslator.coerce(value, _variableTypes[name.text.toLowerCase()]),
        condition);
  }

  void _set(List<Token> tokens, String? condition) {
    for (final part in splitCommas(tokens)) {
      if (part.length > 2 && part[1].isPunct('.')) {
        throw const SqlSyntaxException(
            'SET NEW.column (changing the row being saved) is not supported.');
      }
      if (part.length < 3 ||
          !(part[1].isPunct('=') || part[1].isPunct(':='))) {
        throw const SqlSyntaxException('Unsupported SET statement.');
      }
      _assign(part[0], _render.render(part.sublist(2)), condition);
    }
  }

  void _selectInto(List<Token> tokens, String? condition) {
    final into = findKeyword(tokens, 'INTO');
    if (into == -1) {
      throw const SqlSyntaxException('SELECT without INTO in a trigger.');
    }
    // INTO comes before FROM or at the very end.
    var from = findKeyword(tokens, 'FROM');
    if (from == -1) from = tokens.length;
    final values = splitCommas(tokens.sublist(1, into < from ? into : from));
    final targets = splitCommas(
        tokens.sublist(into + 1, into < from ? from : tokens.length));
    final rest = tokens.sublist(from, into < from ? null : into);
    if (targets.length != values.length || targets.any((t) => t.length != 1)) {
      throw const SqlSyntaxException('Unsupported SELECT ... INTO.');
    }
    for (final (i, target) in targets.indexed) {
      final query = 'SELECT ${_render.render(values[i])} AS v '
          '${_render.render(rest)}';
      // With no matching row MySQL keeps the variable's current value.
      final current = _variables[target.single.text.toLowerCase()];
      _assign(
          target.single,
          'CASE WHEN EXISTS ($query) THEN ($query) ELSE $current END',
          condition);
    }
  }
}

/// The app's on-device database: a SQLite file that accepts the MySQL
/// queries the app is written in, and reads and writes MySQL `.sql` dumps.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'mysql_translator.dart';
import 'sql_tokens.dart';
import 'table_schema.dart';

/// Original MySQL definitions, kept so that backups stay valid MySQL dumps.
const _schemaTable = '_local_mysql_schema';

class ImportSummary {
  const ImportSummary({
    required this.tables,
    required this.rows,
    required this.triggers,
    required this.warnings,
  });

  final int tables;
  final int rows;
  final int triggers;
  final List<String> warnings;
}

class LocalDatabase {
  LocalDatabase._(this._db, this._tables);

  final Database _db;

  /// Schemas by lower-case table name.
  final Map<String, TableSchema> _tables;
  int _lastInsertId = 0;

  static LocalDatabase open(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readWrite);
    try {
      db.execute('PRAGMA busy_timeout = 5000');
      // Lets a scheduled backup read while the app writes.
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA foreign_keys = ON');
      final tables = <String, TableSchema>{};
      for (final row in db.select("SELECT sql FROM $_schemaTable "
          "WHERE kind = 'table' ORDER BY seq")) {
        final table = TableSchema.parse(tokenize(row['sql'] as String));
        tables[table.name.toLowerCase()] = table;
      }
      return LocalDatabase._(db, tables);
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  void close() => _db.close();

  /// Runs one MySQL statement. Values come back as text, the way the MySQL
  /// text protocol returned them.
  List<Map<String, dynamic>> execute(String sql,
      [Map<String, dynamic>? params]) {
    final statement =
        MysqlTranslator(_tables, lastInsertId: _lastInsertId).translate(sql);
    switch (statement.kind) {
      case StatementKind.begin || StatementKind.commit:
        _db.execute(statement.sql);
        return const [];
      case StatementKind.rollback:
        // SQLite may already have rolled back after a serious error.
        if (!_db.autocommit) _db.execute(statement.sql);
        return const [];
      case StatementKind.read || StatementKind.write:
        break;
    }

    final bound = <String, Object?>{};
    for (final name in statement.params) {
      if (params == null || !params.containsKey(name)) {
        throw ArgumentError('There is no parameter with name: $name');
      }
      final value = params[name];
      bound[':$name'] = switch (value) {
        null || num() || String() => value,
        bool() => value ? 1 : 0,
        _ => value.toString(),
      };
    }
    final prepared = _db.prepare(statement.sql);
    try {
      final parameters = StatementParameters.named(bound);
      if (statement.kind == StatementKind.read) {
        final result = prepared.selectWith(parameters);
        return [
          for (final row in result.rows)
            {
              for (final (i, name) in result.columnNames.indexed)
                name: _asText(row[i]),
            },
        ];
      }
      prepared.executeWith(parameters);
      _rememberInsertId(statement);
      return const [];
    } finally {
      prepared.close();
    }
  }

  /// MySQL only changes LAST_INSERT_ID() when it generates an id.
  void _rememberInsertId(TranslatedStatement statement) {
    final auto = statement.insertTable?.autoIncrementColumn;
    if (auto == null || _db.updatedRows == 0) return;
    final columns = statement.insertColumns;
    final hasExplicitId = columns == null ||
        columns.any((c) => c.toLowerCase() == auto.name.toLowerCase());
    if (!hasExplicitId) _lastInsertId = _db.lastInsertRowId;
  }

  static String? _asText(Object? value) => switch (value) {
        null => null,
        double() => _number(value),
        List<int>() => utf8.decode(value, allowMalformed: true),
        _ => value.toString(),
      };

  static String _number(double value) =>
      value == value.truncateToDouble() && value.abs() < 1e15
          ? value.toInt().toString()
          : value.toString();

  // ─── Import ───────────────────────────────────────────────

  /// Builds a new database at [targetPath] from the MySQL dump at [sqlPath].
  /// Throws, leaving no file behind, if any part of it cannot be converted.
  static ImportSummary importDump(String sqlPath, String targetPath) {
    final String script;
    try {
      script = utf8.decode(File(sqlPath).readAsBytesSync());
    } on FormatException {
      throw const SqlSyntaxException('This file is not a text .sql backup.');
    }
    deleteFiles(targetPath);
    final db = sqlite3.open(targetPath);
    var ok = false;
    try {
      final summary = _Importer(db).run(script);
      ok = true;
      return summary;
    } finally {
      db.close();
      if (!ok) deleteFiles(targetPath);
    }
  }

  static void deleteFiles(String path) {
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final file = File('$path$suffix');
      if (file.existsSync()) file.deleteSync();
    }
  }

  // ─── Backup ───────────────────────────────────────────────

  /// Writes all tables, rows and triggers to [path] as a MySQL dump that can
  /// be restored here or on a MySQL server.
  void dump(String path) {
    final out = File(path).openSync(mode: FileMode.write);
    void line([String text = '']) => out.writeStringSync('$text\n');
    // One read transaction, so the dump is a single point in time.
    _db.execute('BEGIN');
    try {
      line('-- Finance App device backup');
      line('-- Generated at: ${DateTime.now().toIso8601String()}');
      line('SET FOREIGN_KEY_CHECKS=0;');
      line();
      final definitions = _db.select('SELECT kind, name, sql FROM '
          '$_schemaTable ORDER BY seq');
      for (final row in definitions.where((r) => r['kind'] == 'table')) {
        final table = _tables[(row['name'] as String).toLowerCase()]!;
        final name = quoteId(table.name);
        line('DROP TABLE IF EXISTS $name;');
        line('${_withCurrentAutoIncrement(row['sql'] as String, table)};');
        line();
        _dumpRows(table, line);
      }
      final programs = definitions.where((r) => r['kind'] == 'program');
      if (programs.isNotEmpty) {
        line(r'DELIMITER $$');
        for (final row in programs) {
          line('${row['sql']} \$\$');
          line();
        }
        line('DELIMITER ;');
      }
      line('SET FOREIGN_KEY_CHECKS=1;');
    } finally {
      _db.execute('COMMIT');
      out.closeSync();
    }
  }

  /// Keeps ids of deleted rows from being reused after a restore.
  String _withCurrentAutoIncrement(String createSql, TableSchema table) {
    if (table.nextAutoIncrement == null) return createSql;
    final rows = _db.select(
        'SELECT seq FROM sqlite_sequence WHERE name = ?', [table.name]);
    if (rows.isEmpty) return createSql;
    final option = createSql.lastIndexOf(
        RegExp(r'AUTO_INCREMENT\s*=\s*\d+', caseSensitive: false));
    return createSql.replaceFirst(
        RegExp(r'AUTO_INCREMENT\s*=\s*\d+', caseSensitive: false),
        'AUTO_INCREMENT=${(rows.first['seq'] as int) + 1}',
        option);
  }

  void _dumpRows(TableSchema table, void Function([String]) line) {
    final columns = table.columns.where((c) => !c.isGenerated).toList();
    final names = columns.map((c) => quoteId(c.name)).join(', ');
    final insert = 'INSERT INTO ${quoteId(table.name)} ($names) VALUES';
    // Batches stay well below MySQL's max_allowed_packet.
    var batch = <String>[];
    var size = 0;
    void flush() {
      if (batch.isEmpty) return;
      line(insert);
      line('${batch.join(',\n')};');
      line();
      batch = [];
      size = 0;
    }

    final select =
        _db.prepare('SELECT $names FROM ${quoteId(table.name)} ORDER BY rowid');
    try {
      final cursor = select.selectCursor();
      while (cursor.moveNext()) {
        final row = cursor.current;
        final values = [
          for (final (i, column) in columns.indexed)
            _literal(row.columnAt(i), column),
        ].join(', ');
        batch.add('($values)');
        size += values.length;
        if (size > 500000) flush();
      }
    } finally {
      select.close();
    }
    flush();
  }

  static String _literal(Object? value, ColumnSchema column) =>
      switch (value) {
        null => 'NULL',
        num() when column.kind == ColumnKind.decimal =>
          value.toStringAsFixed(column.scale),
        int() => '$value',
        double() => _number(value),
        List<int>() when value.isEmpty => "''",
        List<int>() =>
          '0x${value.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}',
        _ => "'${value.toString().replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll('\n', r'\n').replaceAll('\r', r'\r').replaceAll('\x00', r'\0').replaceAll('\x1a', r'\Z')}'",
      };
}

class _Importer {
  _Importer(this._db);

  final Database _db;
  final _tables = <String, TableSchema>{};
  final _triggers = <(List<Token>, String)>[];
  final _skipped = <String>{};
  final _inserts = <String, PreparedStatement>{};
  var _rows = 0;
  var _sequence = 0;

  ImportSummary run(String script) {
    // MySQL dumps also load children before their parents.
    _db.execute('PRAGMA foreign_keys = OFF');
    _db.execute('BEGIN');
    _db.execute('CREATE TABLE $_schemaTable '
        '(seq INTEGER PRIMARY KEY, kind TEXT, name TEXT, sql TEXT)');
    _db.execute('CREATE TABLE $triggerVariablesTable '
        '(name TEXT PRIMARY KEY, value)');

    for (final statement in splitStatements(script)) {
      _statement(statement);
    }
    for (final insert in _inserts.values) {
      insert.close();
    }
    if (_tables.isEmpty) {
      throw const SqlSyntaxException(
          'No tables found. Choose a MySQL .sql backup file.');
    }
    _finishTables();

    // Triggers come last so that loading rows does not fire them.
    final translator = MysqlTranslator(_tables);
    for (final (tokens, raw) in _triggers) {
      final sql = translator.trigger(tokens);
      _run(sql, 'a trigger');
      _saveDefinition('program', '', raw);
    }
    _db.execute('COMMIT');
    _db.execute('PRAGMA foreign_keys = ON');
    _checkStatementsCompile();

    final orphans = _db.select('PRAGMA foreign_key_check').length;
    return ImportSummary(
      tables: _tables.length,
      rows: _rows,
      triggers: _triggers.length,
      warnings: [
        if (orphans > 0) '$orphans row(s) refer to a record that is missing.',
        for (final what in _skipped)
          '$what: kept for backups, but does not run on this device.',
      ],
    );
  }

  void _run(String sql, String what) {
    try {
      _db.execute(sql);
    } on SqliteException catch (error) {
      throw SqlSyntaxException('Could not create $what: ${error.message}');
    }
  }

  void _saveDefinition(String kind, String name, String sql) => _db.execute(
        'INSERT INTO $_schemaTable VALUES (?, ?, ?, ?)',
        [_sequence++, kind, name, sql],
      );

  void _statement(SqlStatement statement) {
    final tokens = statement.tokens;
    switch (tokens.first.upper) {
      case 'SET' ||
            'USE' ||
            'LOCK' ||
            'UNLOCK' ||
            'DROP' ||
            'START' ||
            'BEGIN' ||
            'COMMIT' ||
            'ANALYZE':
        return;
      case 'ALTER' when tokens.last.isWord('KEYS'): // DISABLE / ENABLE KEYS
        return;
      case 'INSERT' || 'REPLACE':
        return _insertRows(tokens);
      case 'CREATE':
        return _create(statement);
      default:
        final preview = tokens.take(4).map((t) => t.text).join(' ');
        throw SqlSyntaxException('Unsupported statement in backup: $preview');
    }
  }

  void _create(SqlStatement statement) {
    final tokens = statement.tokens;
    const kinds = {
      'TABLE', 'TRIGGER', 'PROCEDURE', 'FUNCTION', 'EVENT', 'VIEW', //
      'DATABASE', 'SCHEMA',
    };
    final at = tokens.indexWhere(
        (t) => t.type == TokenType.word && kinds.contains(t.upper));
    final kind = at == -1 ? '' : tokens[at].upper;
    switch (kind) {
      case 'TABLE':
        final table = TableSchema.parse(tokens);
        if (_tables.containsKey(table.name.toLowerCase())) {
          throw SqlSyntaxException('Table ${table.name} appears twice.');
        }
        _run(table.createTableSql, 'table ${table.name}');
        for (final index in table.createIndexSql) {
          _run(index, 'an index on ${table.name}');
        }
        _tables[table.name.toLowerCase()] = table;
        _saveDefinition('table', table.name, statement.rawFrom());
      case 'TRIGGER':
        // Backups from older app versions wrap the full CREATE TRIGGER
        // statement in a second CREATE TRIGGER header. Use the inner one.
        var start = 0;
        for (var i = at; i < tokens.length - 1; i++) {
          if (tokens[i].isWord('ROW') && tokens[i + 1].isWord('CREATE')) {
            start = i + 1;
            break;
          }
        }
        var raw = statement.rawFrom(tokens[start]);
        while (raw.endsWith(';')) {
          raw = raw.substring(0, raw.length - 1).trimRight();
        }
        // mysqldump version comments are only partly inside this text.
        raw = raw.replaceAll(RegExp(r'/\*!\d*|\*/'), ' ').trim();
        _triggers.add((tokenize(raw), raw));
      case 'PROCEDURE' || 'FUNCTION' || 'EVENT' || 'VIEW':
        final name = tokens[at + 1].text;
        _skipped.add('${kind[0]}${kind.substring(1).toLowerCase()} $name');
        var raw = statement
            .rawFrom()
            .replaceAll(RegExp(r'/\*!\d*|\*/'), ' ')
            .trim();
        while (raw.endsWith(';')) {
          raw = raw.substring(0, raw.length - 1).trimRight();
        }
        _saveDefinition('program', name, raw);
      case 'DATABASE' || 'SCHEMA':
        return;
      default:
        throw SqlSyntaxException('Unsupported statement in backup: '
            '${tokens.take(4).map((t) => t.text).join(' ')}');
    }
  }

  void _insertRows(List<Token> tokens) {
    var i = tokens.indexWhere((t) => t.isWord('INTO')) + 1;
    final table = _tables[tokens[i].text.toLowerCase()];
    if (i == 0 || table == null) {
      throw SqlSyntaxException(
          'The backup has rows for an unknown table: ${tokens[i].text}');
    }
    i++;
    var columns = table.columns;
    if (tokens[i].isPunct('(')) {
      final close = matchingParen(tokens, i);
      columns = [
        for (final c in splitCommas(tokens.sublist(i + 1, close)))
          table.column(c.single.text) ??
              (throw SqlSyntaxException(
                  'Unknown column ${table.name}.${c.single.text}')),
      ];
      i = close + 1;
    }
    if (!tokens[i].isWord('VALUES') && !tokens[i].isWord('VALUE')) {
      throw const SqlSyntaxException('Unsupported INSERT in backup.');
    }
    i++;

    final sql = 'INSERT INTO ${quoteId(table.name)} '
        '(${columns.map((c) => quoteId(c.name)).join(', ')}) '
        'VALUES (${List.filled(columns.length, '?').join(', ')})';
    final insert = _inserts[sql] ??= _db.prepare(sql);
    while (i < tokens.length) {
      if (tokens[i].isPunct(',')) {
        i++;
        continue;
      }
      final close = matchingParen(tokens, i);
      final values = splitCommas(tokens.sublist(i + 1, close));
      if (values.length != columns.length) {
        throw SqlSyntaxException('A ${table.name} row has ${values.length} '
            'values for ${columns.length} columns.');
      }
      try {
        insert.execute([
          for (final (index, value) in values.indexed)
            _value(value, columns[index]),
        ]);
      } on SqliteException catch (error) {
        throw SqlSyntaxException(
            'Could not load a row of ${table.name}: ${error.message}');
      }
      _rows++;
      i = close + 1;
    }
  }

  static Object? _value(List<Token> tokens, ColumnSchema column) {
    var token = tokens.last;
    final negative = tokens.length == 2 && tokens.first.isPunct('-');
    if (tokens.length != 1 && !negative) {
      throw SqlSyntaxException(
          'Unsupported value for ${column.name} in backup.');
    }
    switch (token.type) {
      case TokenType.number:
        final text = negative ? '-${token.text}' : token.text;
        return int.tryParse(text) ?? double.parse(text);
      case TokenType.hex:
        final bytes = Uint8List.fromList([
          for (var i = 0; i < token.text.length; i += 2)
            int.parse(token.text.substring(i, i + 2), radix: 16),
        ]);
        return switch (column.kind) {
          ColumnKind.blob => bytes,
          ColumnKind.text => utf8.decode(bytes),
          _ => bytes.fold<int>(0, (value, byte) => value << 8 | byte),
        };
      case TokenType.string:
        // The old MySQL client read BIT columns as a raw byte.
        if (column.kind == ColumnKind.bit) {
          return token.text.codeUnits
              .fold<int>(0, (value, unit) => value << 8 | unit);
        }
        return token.text;
      default:
        if (token.isWord('NULL')) return null;
        if (token.isWord('TRUE')) return 1;
        if (token.isWord('FALSE')) return 0;
        throw SqlSyntaxException(
            'Unsupported value for ${column.name} in backup.');
    }
  }

  /// Continue AUTO_INCREMENT where the server left off, so ids of deleted
  /// rows are not reused.
  void _finishTables() {
    for (final table in _tables.values) {
      final next = table.nextAutoIncrement;
      if (table.autoIncrementColumn == null || next == null) continue;
      final name = quoteString(table.name);
      _db.execute('INSERT INTO sqlite_sequence (name, seq) SELECT $name, 0 '
          'WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = $name)');
      _db.execute('UPDATE sqlite_sequence SET seq = MAX(seq, ${next - 1}) '
          'WHERE name = $name');
    }
  }

  /// SQLite only checks trigger bodies and foreign keys when a statement
  /// uses them. Prepare one of each kind now, so that a problem fails the
  /// import instead of a later save.
  void _checkStatementsCompile() {
    for (final table in _tables.values) {
      final name = quoteId(table.name);
      final columns = table.columns.where((c) => !c.isGenerated);
      for (final sql in [
        'INSERT INTO $name DEFAULT VALUES',
        'DELETE FROM $name',
        'UPDATE $name SET '
            '${columns.map((c) => '${quoteId(c.name)} = NULL').join(', ')}',
      ]) {
        try {
          _db.select('EXPLAIN $sql');
        } on SqliteException catch (error) {
          throw SqlSyntaxException('The triggers or foreign keys of '
              '${table.name} cannot run on this device: ${error.message}');
        }
      }
    }
  }
}

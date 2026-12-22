/// Parses MySQL `CREATE TABLE` statements and rebuilds them for SQLite.
library;

import 'mysql_translator.dart';
import 'sql_tokens.dart';

enum ColumnKind { integer, decimal, real, text, blob, bit }

class ColumnSchema {
  ColumnSchema(this.name, this.kind, {this.scale = 0});

  final String name;
  final ColumnKind kind;

  /// Digits after the decimal point, for [ColumnKind.decimal].
  final int scale;
  bool binaryCollation = false;
  bool isTemporal = false;
  bool notNull = false;
  bool autoIncrement = false;
  bool updatesToNow = false;
  bool get isGenerated => generatedSql != null;
  String? generatedSql;
  String? defaultSql;
}

class ForeignKey {
  const ForeignKey(this.columns, this.parent, this.parentColumns, this.actions);
  final List<String> columns;
  final String parent;
  final List<String> parentColumns;

  /// `ON DELETE ...` / `ON UPDATE ...` clauses.
  final String actions;

  bool get changesChildRows =>
      actions.contains('CASCADE') || actions.contains('SET');
}

class TableSchema {
  TableSchema._(this.name);

  final String name;
  final List<ColumnSchema> columns = [];
  final List<ForeignKey> foreignKeys = [];
  final List<String> _primaryKey = [];
  final List<List<String>> _uniqueKeys = [];
  final List<List<String>> _indexes = [];
  final List<String> _checks = [];

  /// AUTO_INCREMENT=n table option.
  int? nextAutoIncrement;

  ColumnSchema? column(String name) {
    final lower = name.toLowerCase();
    return columns.where((c) => c.name.toLowerCase() == lower).firstOrNull;
  }

  ColumnSchema? get autoIncrementColumn =>
      columns.where((c) => c.autoIncrement).firstOrNull;

  factory TableSchema.parse(List<Token> tokens) {
    final open = tokens.indexWhere((t) => t.isPunct('('));
    if (open < 1) {
      throw const SqlSyntaxException('Unsupported CREATE TABLE statement.');
    }
    final table = TableSchema._(tokens[open - 1].text);
    final close = matchingParen(tokens, open);
    for (final part in splitCommas(tokens.sublist(open + 1, close))) {
      table._addDefinition(part);
    }
    for (var i = close + 1; i < tokens.length; i++) {
      if (tokens[i].isWord('AUTO_INCREMENT')) {
        table.nextAutoIncrement = int.tryParse(
            tokens.skip(i + 1).firstWhere((t) => !t.isPunct('=')).text);
      }
    }
    return table;
  }

  void _addDefinition(List<Token> part) {
    final first = part.first;
    if (first.type != TokenType.word) return _addColumn(part);
    var i = 0;
    if (first.isWord('CONSTRAINT')) {
      // The constraint name is optional.
      i = const {'PRIMARY', 'UNIQUE', 'FOREIGN', 'CHECK'}
              .contains(part[1].upper) &&
              part[1].type == TokenType.word
          ? 1
          : 2;
    }
    List<String> names(int open) => [
          // Drops index prefix lengths (`COL`(10)) and ASC/DESC.
          for (final item
              in splitCommas(part.sublist(open + 1, matchingParen(part, open))))
            item.first.text,
        ];
    int openParen() => part.indexWhere((t) => t.isPunct('('), i);

    switch (part[i].upper) {
      case 'PRIMARY':
        _primaryKey.addAll(names(openParen()));
      case 'UNIQUE':
        _uniqueKeys.add(names(openParen()));
      case 'KEY' || 'INDEX':
        _indexes.add(names(openParen()));
      case 'FULLTEXT' || 'SPATIAL':
        break;
      case 'CHECK':
        final open = openParen();
        _checks.add(MysqlTranslator.expression(
            part.sublist(open, matchingParen(part, open) + 1)));
      case 'FOREIGN':
        final open = openParen();
        final references = findKeyword(part, 'REFERENCES');
        final parentOpen =
            part.indexWhere((t) => t.isPunct('('), references);
        final parentClose = matchingParen(part, parentOpen);
        foreignKeys.add(ForeignKey(
          names(open),
          part[parentOpen - 1].text,
          names(parentOpen),
          part.skip(parentClose + 1).map((t) => t.upper).join(' '),
        ));
      default:
        _addColumn(part);
    }
  }

  void _addColumn(List<Token> part) {
    final name = part[0].text;
    final type = part[1].upper;
    var i = 2;
    var arguments = const <List<Token>>[];
    if (i < part.length && part[i].isPunct('(')) {
      final close = matchingParen(part, i);
      arguments = splitCommas(part.sublist(i + 1, close));
      i = close + 1;
    }
    final kind = switch (type) {
      'TINYINT' ||
      'SMALLINT' ||
      'MEDIUMINT' ||
      'INT' ||
      'INTEGER' ||
      'BIGINT' ||
      'YEAR' ||
      'BOOL' ||
      'BOOLEAN' =>
        ColumnKind.integer,
      'DECIMAL' || 'NUMERIC' || 'DEC' || 'FIXED' => ColumnKind.decimal,
      'FLOAT' || 'DOUBLE' || 'REAL' => ColumnKind.real,
      'BIT' => ColumnKind.bit,
      'CHAR' ||
      'VARCHAR' ||
      'TINYTEXT' ||
      'TEXT' ||
      'MEDIUMTEXT' ||
      'LONGTEXT' ||
      'ENUM' ||
      'SET' ||
      'JSON' ||
      'DATE' ||
      'TIME' ||
      'DATETIME' ||
      'TIMESTAMP' =>
        ColumnKind.text,
      'BINARY' ||
      'VARBINARY' ||
      'TINYBLOB' ||
      'BLOB' ||
      'MEDIUMBLOB' ||
      'LONGBLOB' =>
        ColumnKind.blob,
      _ => throw SqlSyntaxException(
          'Column type $type ($name.$name in ${this.name}) is not supported.'),
    };
    final column = ColumnSchema(
      name,
      kind,
      scale: kind == ColumnKind.decimal && arguments.length > 1
          ? int.parse(arguments[1].single.text)
          : 0,
    )..isTemporal =
        const {'DATE', 'TIME', 'DATETIME', 'TIMESTAMP'}.contains(type);

    bool word(int index, String text) =>
        index < part.length && part[index].isWord(text);
    bool paren(int index) => index < part.length && part[index].isPunct('(');

    while (i < part.length) {
      switch (part[i].upper) {
        case 'NOT' when word(i + 1, 'NULL'):
          column.notNull = true;
          i += 2;
        case 'AUTO_INCREMENT':
          column.autoIncrement = true;
          i++;
        case 'PRIMARY':
          _primaryKey.add(name);
          i += word(i + 1, 'KEY') ? 2 : 1;
        case 'UNIQUE':
          _uniqueKeys.add([name]);
          i += word(i + 1, 'KEY') ? 2 : 1;
        case 'COLLATE':
          column.binaryCollation = part[i + 1].text.endsWith('_bin');
          i += 2;
        case 'CHARACTER' || 'CHARSET':
          i += part[i].isWord('CHARSET') ? 2 : 3;
        case 'COMMENT' || 'COLUMN_FORMAT' || 'STORAGE':
          i += 2;
        case 'ON' when word(i + 1, 'UPDATE'):
          column.updatesToNow = true;
          i += 3;
          if (paren(i)) i = matchingParen(part, i) + 1;
        case 'DEFAULT':
          i++;
          var end = i + 1;
          if (part[i].isPunct('(')) {
            end = matchingParen(part, i) + 1;
            column.defaultSql =
                MysqlTranslator.expression(part.sublist(i, end));
          } else if (part[i].isPunct('-') || part[i].isPunct('+')) {
            end = i + 2;
            column.defaultSql = '${part[i].text}${part[i + 1].text}';
          } else if (const {'CURRENT_TIMESTAMP', 'NOW', 'LOCALTIMESTAMP'}
              .contains(part[i].upper) &&
              part[i].type == TokenType.word) {
            if (paren(end)) end = matchingParen(part, end) + 1;
            column.defaultSql = 'CURRENT_TIMESTAMP';
          } else {
            column.defaultSql = part[i].sql;
          }
          i = end;
        case 'GENERATED' || 'AS':
          final open = part.indexWhere((t) => t.isPunct('('), i);
          final close = matchingParen(part, open);
          final expression =
              MysqlTranslator.expression(part.sublist(open + 1, close));
          // MySQL rounds the result to the column's type.
          column.generatedSql = MysqlTranslator.coerce(expression, column);
          i = close + 1;
          if (word(i, 'STORED') || word(i, 'VIRTUAL')) {
            column.generatedSql = '(${column.generatedSql}) ${part[i].upper}';
            i++;
          } else {
            column.generatedSql = '(${column.generatedSql}) VIRTUAL';
          }
        case 'CHECK':
          final close = matchingParen(part, i + 1);
          _checks
              .add(MysqlTranslator.expression(part.sublist(i + 1, close + 1)));
          i = close + 1;
        case 'NULL' ||
              'UNSIGNED' ||
              'SIGNED' ||
              'ZEROFILL' ||
              'VISIBLE' ||
              'INVISIBLE' ||
              'KEY' ||
              'PRECISION':
          i++;
        default:
          throw SqlSyntaxException('Unsupported option "${part[i].text}" on '
              'column ${this.name}.$name.');
      }
    }
    columns.add(column);
  }

  String get createTableSql {
    final auto = autoIncrementColumn;
    final lines = <String>[
      for (final column in columns) _columnSql(column),
      if (_primaryKey.isNotEmpty &&
          !(auto != null &&
              _primaryKey.length == 1 &&
              _primaryKey.single.toLowerCase() == auto.name.toLowerCase()))
        // SQLite allows one primary key: AUTO_INCREMENT takes it.
        '${auto == null ? 'PRIMARY KEY' : 'UNIQUE'} (${_ids(_primaryKey)})',
      for (final key in _uniqueKeys) 'UNIQUE (${_ids(key)})',
      for (final check in _checks) 'CHECK $check',
      for (final key in foreignKeys)
        'FOREIGN KEY (${_ids(key.columns)}) REFERENCES '
            '${quoteId(key.parent)} (${_ids(key.parentColumns)}) ${key.actions}',
    ];
    return 'CREATE TABLE ${quoteId(name)} (\n  ${lines.join(',\n  ')}\n)';
  }

  List<String> get createIndexSql => [
        for (final (i, key) in _indexes.indexed)
          'CREATE INDEX ${quoteId('idx_${name}_$i')} '
              'ON ${quoteId(name)} (${_ids(key)})',
      ];

  static String _ids(List<String> names) => names.map(quoteId).join(', ');

  static String _columnSql(ColumnSchema c) {
    if (c.autoIncrement) {
      return '${quoteId(c.name)} INTEGER PRIMARY KEY AUTOINCREMENT';
    }
    final type = switch (c.kind) {
      ColumnKind.integer || ColumnKind.bit => 'INT',
      ColumnKind.decimal => 'NUMERIC',
      ColumnKind.real => 'REAL',
      // MySQL's default collations ignore case.
      ColumnKind.text => c.binaryCollation || c.isTemporal
          ? 'TEXT'
          : 'TEXT COLLATE NOCASE',
      ColumnKind.blob => 'BLOB',
    };
    return [
      quoteId(c.name),
      type,
      if (c.notNull) 'NOT NULL',
      if (c.isGenerated) 'GENERATED ALWAYS AS ${c.generatedSql}',
      if (!c.isGenerated && c.defaultSql != null) 'DEFAULT ${c.defaultSql}',
    ].join(' ');
  }
}

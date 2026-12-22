import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'local_db/local_database.dart';

export 'local_db/local_database.dart' show ImportSummary;

/// The database lives on this device, so there is nothing to configure.
/// Kept so that callers can go on passing a config to [MySqlService].
class MySqlConfig {
  const MySqlConfig();

  static MySqlConfig fromDotEnv() => const MySqlConfig();
}

abstract interface class SqlTransaction {
  Future<List<Map<String, dynamic>>> read(String query,
      [Map<String, dynamic>? params]);
  Future<void> write(String query, [Map<String, dynamic>? params]);
}

class SqlCommitUnconfirmedException implements Exception {
  const SqlCommitUnconfirmedException(this.cause);
  final Object cause;

  @override
  String toString() =>
      'Redemption outcome is unconfirmed. Refresh the card balance '
      'and transactions before trying again. ($cause)';
}

/// No backup has been imported yet.
class LocalDatabaseMissingException implements Exception {
  const LocalDatabaseMissingException();

  @override
  String toString() => 'There is no data on this device yet. Open '
      'More Options > Import Backup and choose a .sql backup.';
}

class _SqlTransaction implements SqlTransaction {
  const _SqlTransaction(this._service);
  final MySqlService _service;

  @override
  Future<List<Map<String, dynamic>>> read(String query,
          [Map<String, dynamic>? params]) =>
      _service._run(query, params);

  @override
  Future<void> write(String query, [Map<String, dynamic>? params]) =>
      _service._run(query, params);
}

/// Marks the code running inside one database transaction.
class _TransactionScope {
  bool active = true;
}

/// Runs the app's MySQL queries on the on-device database.
class MySqlService {
  static final MySqlService _instance = MySqlService._internal();

  factory MySqlService() => _instance;

  MySqlService._internal();

  static const _fileName = 'finance.db';

  String? _directory;
  LocalDatabase? _db;

  /// Completes when the last queued operation is done.
  Future<void> _queue = Future.value();

  Future<String> _databasePath() async {
    final directory = _directory ??=
        (await getApplicationSupportDirectory()).path;
    await Directory(directory).create(recursive: true);
    return '$directory/$_fileName';
  }

  /// Whether a backup has been imported on this device.
  Future<bool> hasDatabase() async => File(await _databasePath()).exists();

  Future<void> connect([MySqlConfig config = const MySqlConfig()]) async {
    await _open();
  }

  Future<LocalDatabase> _open() async {
    final path = await _databasePath();
    if (_db case final db?) return db;
    if (!File(path).existsSync()) throw const LocalDatabaseMissingException();
    return _db = LocalDatabase.open(path);
  }

  /// The local connection stays open: closing it would break other screens'
  /// running transactions and gains nothing.
  Future<void> disconnect() async {}

  /// Runs [action] when no other operation or transaction is running. Code
  /// already inside a transaction goes straight ahead.
  Future<T> _exclusive<T>(Future<T> Function() action) async {
    final scope = Zone.current[this];
    if (scope is _TransactionScope && scope.active) return action();

    final previous = _queue;
    final done = Completer<void>();
    _queue = done.future;
    await previous;
    try {
      return await action();
    } finally {
      done.complete();
    }
  }

  Future<List<Map<String, dynamic>>> _run(
    String query, [
    Map<String, dynamic>? params,
  ]) =>
      _exclusive(() async => (await _open()).execute(query, params));

  Future<Map<String, dynamic>> executeReadQuery(
    String query, [
    Map<String, dynamic>? params,
  ]) async =>
      {'rows': await _run(query, params)};

  Future<void> executeWriteQuery(
    String query, [
    Map<String, dynamic>? params,
  ]) async {
    await _run(query, params);
  }

  /// Runs [body] in a database transaction, rolling back and rethrowing on
  /// error. Queries from outside [body] wait until it is finished. Inside
  /// another transaction, [body] becomes part of that one.
  Future<T> inTransaction<T>(Future<T> Function() body) {
    final outer = Zone.current[this];
    if (outer is _TransactionScope && outer.active) return body();

    return _exclusive(() async {
      final db = await _open();
      final scope = _TransactionScope();
      db.execute('START TRANSACTION');
      try {
        final result = await runZoned(body, zoneValues: {this: scope});
        db.execute('COMMIT');
        return result;
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      } finally {
        scope.active = false;
      }
    });
  }

  Future<void> runTransaction(
    MySqlConfig config,
    Future<void> Function(SqlTransaction) action,
  ) =>
      inTransaction(() => action(_SqlTransaction(this)));

  /// Replaces all data on this device with the MySQL backup at [sqlPath].
  /// The current data is untouched unless the whole backup loads.
  Future<ImportSummary> importSqlBackup(String sqlPath) async {
    final path = await _databasePath();
    final incoming = '$path.import';
    final summary = await _importInBackground(sqlPath, incoming);
    await _exclusive(() async {
      _db?.close();
      _db = null;
      // The old file's leftovers must not be applied to the new one.
      for (final suffix in const ['-wal', '-shm']) {
        final file = File('$path$suffix');
        if (file.existsSync()) file.deleteSync();
      }
      File(incoming).renameSync(path);
    });
    return summary;
  }

  // Static, so the isolate does not capture (and try to copy) the service.
  static Future<ImportSummary> _importInBackground(
          String sqlPath, String targetPath) =>
      Isolate.run(() => LocalDatabase.importDump(sqlPath, targetPath));

  /// Writes a MySQL `.sql` dump of the device's data and returns its path.
  Future<String> backupDatabaseWithMysqldump({
    String? outputDirectoryPath,
    String fileNamePrefix = 'mysql_dump',
  }) async {
    final path = await _databasePath();
    if (!File(path).existsSync()) throw const LocalDatabaseMissingException();
    final directory = Directory(outputDirectoryPath ??
        (await getApplicationDocumentsDirectory()).path);
    await directory.create(recursive: true);

    final timestamp =
        DateTime.now().toIso8601String().replaceAll(RegExp('[:.]'), '-');
    final filePath = '${directory.path}/$fileNamePrefix-$timestamp.sql';
    // Write under another name first: a half-written file is not a backup.
    final partial = '$filePath.part';
    await _dumpInBackground(path, partial);
    await File(partial).rename(filePath);
    return filePath;
  }

  static Future<void> _dumpInBackground(String databasePath, String outPath) =>
      Isolate.run(() {
        final db = LocalDatabase.open(databasePath);
        try {
          db.dump(outPath);
        } finally {
          db.close();
        }
      });

  /// Uses the database in [directory] instead of the app's own.
  @visibleForTesting
  void useDirectory(String directory) {
    _db?.close();
    _db = null;
    _directory = directory;
  }
}

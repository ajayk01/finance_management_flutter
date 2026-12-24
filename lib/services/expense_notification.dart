import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_data_cache.dart';
import 'direct_expense_service.dart';
import 'irctc_booking_notification.dart';
import 'mysql_service.dart';

/// Handles the "Add Transaction" push: a spend that is not in the database
/// yet, so it carries the details but no transaction id.
class ExpenseNotification {
  const ExpenseNotification._({
    required this.amount,
    required this.description,
    this.accountId,
    this.accountLast4,
  });

  final double amount;
  final String description;

  /// `Accounts.ID`; null when the sender could not map the account.
  final int? accountId;
  final String? accountLast4;

  /// Key under which the FCM message id travels with the push data.
  static const messageIdKey = '_messageId';

  static const _savedKey = 'saved_expense_pushes';
  static const _maxRemembered = 100;
  static final _running = <String, Future<int?>>{};

  /// The id of the existing transaction [data] refers to, if any.
  static String? transactionId(Map<String, dynamic> data) =>
      _text(data, 'tnxId') ?? _text(data, 'transactionId');

  /// Null when [data] is not a new expense.
  static ExpenseNotification? parse(Map<String, dynamic> data) {
    if (IrctcBookingNotification.isBookingData(data) ||
        transactionId(data) != null) {
      return null;
    }
    final amount =
        double.tryParse((_text(data, 'amount') ?? '').replaceAll(',', ''));
    if (amount == null || !amount.isFinite || amount <= 0) return null;
    return ExpenseNotification._(
      amount: amount,
      description: _text(data, 'description') ?? '',
      accountId: int.tryParse(_text(data, 'accountId') ??
          _text(data, 'fromAccountId') ??
          _text(data, 'id') ??
          ''),
      accountLast4: _text(data, 'accountLast4'),
    );
  }

  /// Saves the expense in [data], dated now, and returns its transaction id.
  /// The same push is saved only once; later calls return the first id.
  /// Null when it has no usable account, so nothing was saved.
  static Future<int?> save(Map<String, dynamic> data) {
    final messageId = _text(data, messageIdKey);
    if (messageId == null) return _save(data, null);
    return _running[messageId] ??= _save(data, messageId)
        .whenComplete(() {
      // Not `=>`: returning the removed future would make it await itself.
      _running.remove(messageId);
    });
  }

  static Future<int?> _save(
      Map<String, dynamic> data, String? messageId) async {
    final expense = parse(data);
    if (expense == null) return null;

    final prefs = await SharedPreferences.getInstance();
    // The push may have been saved by the background isolate.
    await prefs.reload();
    final saved = prefs.getStringList(_savedKey) ?? const <String>[];
    if (messageId != null) {
      for (final entry in saved) {
        final split = entry.lastIndexOf('|');
        if (entry.substring(0, split) == messageId) {
          return int.parse(entry.substring(split + 1));
        }
      }
    }

    final accountId = expense.accountId;
    if (accountId == null) return null;
    final result = await MySqlService().executeReadQuery(
      'SELECT ACCOUNT_TYPE FROM Accounts WHERE ID = :id AND IS_ACTIVE = 1',
      {'id': accountId},
    );
    final rows = result['rows'] as List;
    final type = rows.isEmpty
        ? null
        : switch ((rows.first as Map)['ACCOUNT_TYPE'].toString()) {
            '1' => 'Bank',
            '2' => 'Credit Card',
            _ => null,
          };
    if (type == null) {
      debugPrint('[Expense] No active bank or card account $accountId');
      return null;
    }

    final added = await DirectExpenseService.addExpense(
      amount: expense.amount,
      date: DateTime.now().toIso8601String(),
      account: {'id': accountId, 'type': type},
      description: expense.description,
    );
    final id = added['transactionId'] as int;
    if (messageId != null) {
      final entries = [...saved, '$messageId|$id'];
      await prefs.setStringList(
        _savedKey,
        entries.length > _maxRemembered
            ? entries.sublist(entries.length - _maxRemembered)
            : entries,
      );
    }
    AppDataCache().invalidateAccountsCache();
    AppDataCache().invalidateAllTransactionCaches();
    return id;
  }

  static String? _text(Map<String, dynamic> data, String key) {
    final value = data[key]?.toString().trim() ?? '';
    return value.isEmpty ? null : value;
  }
}

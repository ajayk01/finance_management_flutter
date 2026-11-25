import 'dart:convert';


import 'mysql_service.dart';
import 'splitwise_config.dart';
import 'splitwise_session_service.dart';
import '../utils/combined_reward_cap.dart';
import '../utils/linked_charges.dart';
import '../utils/value_parsing.dart';

class DirectExpenseService {
  static const int _transactionTypeExpense = 1;

  /// REWARD_PER_AMOUNT of a plain percentage cap, also used when it is unset.
  static const double defaultRewardPerAmount = 100;

  /// Points a cap earns on [amount]:
  /// - [rewardPerAmount] is 100 (or unset): capPercentage is a plain percent,
  ///   floor(amount x capPercentage / 100). e.g. 299 at 10% = 29.9 -> 29.
  /// - any other [rewardPerAmount]: points per full block of that size,
  ///   floor(amount / rewardPerAmount) x capPercentage. e.g. 1849 with 4 pts
  ///   per 200 = 9 blocks x 4 = 36; the part below one block earns nothing.
  static int calculateRewardPoints({
    required double amount,
    required double capPercentage,
    required double rewardPerAmount,
  }) {
    if (amount <= 0 || capPercentage <= 0) return 0;
    // Small epsilons keep e.g. 300 x 10 / 100 at 30 and 600 / 200 at 3
    // despite floating-point error.
    if (rewardPerAmount <= 0 || rewardPerAmount == defaultRewardPerAmount) {
      return (amount * capPercentage / 100 + 1e-9).floor();
    }
    final blocks = (amount / rewardPerAmount + 1e-9).floor();
    return (blocks * capPercentage + 1e-9).floor();
  }

  static Future<Map<String, dynamic>> addExpense({
    required double amount,
    double charges = 0,
    required String date,
    required Map<String, dynamic> account,
    String? description,
    String? categoryId,
    String? subCategoryId,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
    bool includeSplitwise = false,
    String? splitwiseGroupId,
    List<String>? splitwiseUserIds,
    String? splitType,
    Map<String, double>? customAmounts,
    Future<void> Function()? reauthenticateSplitwise,
  }) async {
    final parsedAccount = _parseAccount(account);
    final epochTime = _parseDateToEpoch(date);
    final shouldUseSplitwise = includeSplitwise &&
        splitwiseGroupId != null &&
        splitwiseGroupId.trim().isNotEmpty &&
        splitwiseUserIds != null &&
        splitwiseUserIds.isNotEmpty;

    final splitPayload = shouldUseSplitwise
        ? _buildSplitPayload(
            amount: amount,
            splitwiseUserIds: splitwiseUserIds,
            splitType: splitType,
            customAmounts: customAmounts,
          )
        : null;

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    try {
      String? splitwiseTransactionId;

      if (shouldUseSplitwise && splitPayload != null) {
        final splitwiseResponse = await _createSplitwiseExpense(
          amount: splitPayload.total,
          description: (description == null || description.trim().isEmpty)
              ? 'No description'
              : description,
          groupId: splitwiseGroupId,
          userIds: splitwiseUserIds,
          splitType: 'custom',
          customAmounts: splitPayload.customAmounts,
          date: date,
          reauthenticate: reauthenticateSplitwise,
        );
        splitwiseTransactionId = _splitwiseExpenseId(splitwiseResponse);
      }

      return await service.inTransaction(() async {
        final transactionId = await _insertExpenseTransaction(
          service: service,
          amount: amount,
          epochTime: epochTime,
          description: description,
          accountId: parsedAccount.id,
          categoryId: categoryId,
          subCategoryId: subCategoryId,
        );

        if (shouldUseSplitwise &&
            splitPayload != null &&
            splitwiseTransactionId != null) {
          await _recordSplitwiseShares(
            service: service,
            splitwiseTransactionId: splitwiseTransactionId,
            transactionId: transactionId,
            splitwiseUserIds: splitwiseUserIds,
            customAmounts: splitPayload.customAmounts,
            epochTime: epochTime,
            description: description,
            categoryId: categoryId,
            subCategoryId: subCategoryId,
          );
        }

        if (capId != null &&
            capId.trim().isNotEmpty &&
            parsedAccount.type == 'Credit Card') {
          await createCreditCardTransaction(
            service: service,
            transactionId: transactionId,
            creditCardId: parsedAccount.id.toString(),
            capId: capId,
            amount: amount + charges,
            mccCodeId: mccCodeId,
            mccLocationId: mccLocationId,
          );
        }

        if (charges > 0) {
          final chargesCategory = await _getChargesCategoryIds(service);
          await _insertExpenseTransaction(
            service: service,
            amount: charges,
            epochTime: epochTime,
            description: chargesNote(transactionId),
            accountId: parsedAccount.id,
            categoryId: chargesCategory.categoryId,
            subCategoryId: chargesCategory.subCategoryId,
          );
        }

        return <String, dynamic>{
          'success': true,
          'message': 'Expense added successfully.',
          'transactionId': transactionId,
          'splitwiseTransactionId': splitwiseTransactionId,
        };
      });
    } finally {
      await service.disconnect();
    }
  }

  static Future<Map<String, dynamic>> updateExpense({
    required String id,
    required double amount,
    double charges = 0,
    required String date,
    required Map<String, dynamic> account,
    required String categoryId,
    String? subCategoryId,
    String? description,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
    bool updateSplitwise = true,
    bool includeSplitwise = false,
    String? splitwiseGroupId,
    List<String>? splitwiseUserIds,
    String? splitType,
    Map<String, double>? customAmounts,
    Future<void> Function()? reauthenticateSplitwise,
  }) async {
    try {
      final transactionId = int.tryParse(id);
      if (transactionId == null || transactionId <= 0) {
        throw ArgumentError('Invalid transaction id: $id');
      }

      final parsedAccount = _parseAccount(account);
      final epochTime = _parseDateToEpoch(date);

      final shouldUseSplitwise = includeSplitwise &&
          splitwiseGroupId != null &&
          splitwiseGroupId.trim().isNotEmpty &&
          splitwiseUserIds != null &&
          splitwiseUserIds.isNotEmpty;

      final splitPayload = shouldUseSplitwise
          ? _buildSplitPayload(
              amount: amount,
              splitwiseUserIds: splitwiseUserIds,
              splitType: splitType,
              customAmounts: customAmounts,
            )
          : null;

      final config = MySqlConfig.fromDotEnv();
      final service = MySqlService();
      await service.connect(config);

      try {
        return await service.inTransaction(() async {
          await service.executeWriteQuery(
            '''
UPDATE Transactions
SET DATE = :date,
    NOTES = :notes,
    AMOUNT = :amount,
  TRANSCATION_TYPE = :transactionType,
    FROM_ACCOUNT_ID = :fromAccountId,
  TO_ACCOUNT_ID = NULL,
    CATEGORY_ID = :categoryId,
    SUB_CATEGORY_ID = :subCategoryId
WHERE ID = :id
''',
            {
              'date': epochTime,
              'notes': (description ?? '').trim(),
              'amount': amount,
              'fromAccountId': parsedAccount.id,
              'categoryId': int.parse(categoryId),
              'subCategoryId': parseOptionalInt(subCategoryId),
              'id': transactionId,
              'transactionType': _transactionTypeExpense,
            },
          );

          if (parsedAccount.type == 'Credit Card') {
            await service.executeWriteQuery(
              'DELETE FROM CreditCardTransactions WHERE TRANSACTION_ID = :id',
              {'id': transactionId},
            );

            if (capId != null && capId.trim().isNotEmpty) {
              await createCreditCardTransaction(
                service: service,
                transactionId: transactionId,
                creditCardId: parsedAccount.id.toString(),
                capId: capId,
                amount: amount + charges,
                mccCodeId: mccCodeId,
                mccLocationId: mccLocationId,
              );
            }
          }

          if (updateSplitwise) {
            final existingSplitwiseRows = await service.executeReadQuery(
              '''
SELECT SPLITWISE_TRANSACTION_ID, FRIEND_ID, SPLITED_TRANSACTION_ID
FROM SplitwiseTransactions
WHERE TRANSACTION_ID = $transactionId
''',
            );

            final existingRows =
                (existingSplitwiseRows['rows'] as List? ?? const <dynamic>[])
                    .map((row) => Map<String, dynamic>.from(row as Map))
                    .toList();

            if (existingRows.isNotEmpty) {
              final splitwiseIds = existingRows
                  .map((row) => row['SPLITWISE_TRANSACTION_ID']?.toString() ?? '')
                  .where((value) => value.isNotEmpty)
                  .toSet();

              for (final splitwiseId in splitwiseIds) {
                await _deleteSplitwiseExpense(
                  splitwiseId,
                  reauthenticate: reauthenticateSplitwise,
                );
              }

              final dummyTxIds = existingRows
                  .map((row) => parseInt(row['SPLITED_TRANSACTION_ID']))
                  .where((id) => id != null)
                  .cast<int>()
                  .toSet();

              await service.executeWriteQuery(
                'DELETE FROM SplitwiseTransactions WHERE TRANSACTION_ID = :id',
                {'id': transactionId},
              );

              for (final dummyTxId in dummyTxIds) {
                await service.executeWriteQuery(
                  'DELETE FROM Transactions WHERE ID = :id AND AMOUNT = 0',
                  {'id': dummyTxId},
                );
              }
            }

            if (shouldUseSplitwise && splitPayload != null) {
              final splitwiseResponse = await _createSplitwiseExpense(
                amount: splitPayload.total,
                description: (description == null || description.trim().isEmpty)
                    ? 'No description'
                    : description,
                groupId: splitwiseGroupId,
                userIds: splitwiseUserIds,
                splitType: 'custom',
                customAmounts: splitPayload.customAmounts,
                date: date,
                reauthenticate: reauthenticateSplitwise,
              );

              final splitwiseTransactionId =
                  _splitwiseExpenseId(splitwiseResponse);

              if (splitwiseTransactionId != null) {
                await _recordSplitwiseShares(
                  service: service,
                  splitwiseTransactionId: splitwiseTransactionId,
                  transactionId: transactionId,
                  splitwiseUserIds: splitwiseUserIds,
                  customAmounts: splitPayload.customAmounts,
                  epochTime: epochTime,
                  description: description,
                  categoryId: categoryId,
                  subCategoryId: subCategoryId,
                );
              }
            }
          }

          // The form shows the expense's current charges, so the saved value
          // replaces them instead of adding another charges row.
          await service.executeWriteQuery(
            'DELETE FROM Transactions WHERE NOTES = :note',
            {'note': chargesNote(transactionId)},
          );
          if (charges > 0) {
            final chargesCategory = await _getChargesCategoryIds(service);
            await _insertExpenseTransaction(
              service: service,
              amount: charges,
              epochTime: epochTime,
              description: chargesNote(transactionId),
              accountId: parsedAccount.id,
              categoryId: chargesCategory.categoryId,
              subCategoryId: chargesCategory.subCategoryId,
            );
          }

          return <String, dynamic>{
            'success': true,
            'message': 'Expense updated successfully.',
          };
        });
      } finally {
        await service.disconnect();
      }
    } catch (error, stackTrace) {
      print('❌ updateExpense Error: $error');
      print('Stack trace: $stackTrace');
      rethrow;
    }
  }

  static _ParsedAccount _parseAccount(Map<String, dynamic> account) {
    final id = account['id']?.toString() ?? '';
    final type = account['type']?.toString() ?? '';

    final parsedId = int.tryParse(id);
    if (parsedId == null || parsedId <= 0) {
      throw ArgumentError('Invalid account id: $id');
    }

    if (type != 'Bank' && type != 'Credit Card') {
      throw ArgumentError('Invalid account type: $type');
    }

    return _ParsedAccount(id: parsedId, type: type);
  }

  static int _parseDateToEpoch(String date) {
    try {
      return DateTime.parse(date).millisecondsSinceEpoch;
    } catch (_) {
      throw ArgumentError('Invalid date: $date. Expected yyyy-MM-dd');
    }
  }

  static _SplitPayload _buildSplitPayload({
    required double amount,
    required List<String> splitwiseUserIds,
    required String? splitType,
    required Map<String, double>? customAmounts,
  }) {
    if (splitwiseUserIds.isEmpty) {
      throw ArgumentError('splitwiseUserIds cannot be empty');
    }

    final shouldUseCustom =
        splitType == 'custom' && customAmounts != null && customAmounts.isNotEmpty;

    if (shouldUseCustom) {
      final total = customAmounts.values.fold<double>(0, (sum, v) => sum + v);
      if ((total - amount).abs() > 0.01) {
        throw StateError(
          'Custom amounts must total the expense amount. Total: $total, Expected: $amount',
        );
      }
      return _SplitPayload(customAmounts: Map<String, double>.from(customAmounts), total: total);
    }

    final totalCents = (amount * 100).round();
    final baseCents = totalCents ~/ splitwiseUserIds.length;
    final remainderCents = totalCents - (baseCents * splitwiseUserIds.length);

    final computed = <String, double>{};
    for (var i = 0; i < splitwiseUserIds.length; i++) {
      final cents = baseCents + (i < remainderCents ? 1 : 0);
      computed[splitwiseUserIds[i]] = cents / 100;
    }

    final total = computed.values.fold<double>(0, (sum, v) => sum + v);
    return _SplitPayload(customAmounts: computed, total: total);
  }

  static Future<Map<String, int>> _createSplitwiseToDbMapping(
    MySqlService service,
  ) async {
    final results = await service.executeReadQuery(
      '''
SELECT ID, SPLITWISE_FRIEND_ID
FROM SplitwiseFriends
WHERE SPLITWISE_FRIEND_ID IS NOT NULL
''',
    );

    final mapping = <String, int>{};
    final rows = (results['rows'] as List? ?? const <dynamic>[]);
    for (final row in rows) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final splitwiseId = rowMap['SPLITWISE_FRIEND_ID']?.toString();
      final dbId = parseInt(rowMap['ID']);
      if (splitwiseId != null && splitwiseId.isNotEmpty && dbId != null) {
        mapping[splitwiseId] = dbId;
      }
    }

    return mapping;
  }

  static Future<int> _insertExpenseTransaction({
    required MySqlService service,
    required double amount,
    required int epochTime,
    required String? description,
    required int accountId,
    required String? categoryId,
    required String? subCategoryId,
  }) async {
    await service.executeWriteQuery(
      '''
INSERT INTO Transactions (
    DATE,
    NOTES,
    AMOUNT,
    FROM_ACCOUNT_ID,
    CATEGORY_ID,
    SUB_CATEGORY_ID,
    TRANSCATION_TYPE
) VALUES (
    :date,
    :notes,
    :amount,
    :fromAccountId,
    :categoryId,
    :subCategoryId,
    :transactionType
)
''',
      {
        'date': epochTime,
        'notes': (description ?? '').trim(),
        'amount': amount,
        'fromAccountId': accountId,
        'categoryId': parseOptionalInt(categoryId),
        'subCategoryId': parseOptionalInt(subCategoryId),
        'transactionType': _transactionTypeExpense,
      },
    );

    return _readLastInsertId(service);
  }

  static Future<int> _insertDummyTransaction({
    required MySqlService service,
    required int epochTime,
    required String? description,
    required String? categoryId,
    required String? subCategoryId,
  }) async {
    await service.executeWriteQuery(
      '''
INSERT INTO Transactions (
    DATE,
    NOTES,
    AMOUNT,
    FROM_ACCOUNT_ID,
    CATEGORY_ID,
    SUB_CATEGORY_ID,
    TRANSCATION_TYPE
) VALUES (
    :date,
    :notes,
    0,
    NULL,
    :categoryId,
    :subCategoryId,
    :transactionType
)
''',
      {
        'date': epochTime,
        'notes': (description ?? '').trim(),
        'categoryId': parseOptionalInt(categoryId),
        'subCategoryId': parseOptionalInt(subCategoryId),
        'transactionType': _transactionTypeExpense,
      },
    );

    return _readLastInsertId(service);
  }

  static Future<void> _insertSplitwiseTransaction({
    required MySqlService service,
    required String splitwiseTransactionId,
    required int transactionId,
    required int friendId,
    required double splitAmount,
    required int splitedTransactionId,
  }) async {
    await service.executeWriteQuery(
      '''
INSERT INTO SplitwiseTransactions (
    SPLITWISE_TRANSACTION_ID,
    TRANSACTION_ID,
    FRIEND_ID,
    SPLITED_AMOUNT,
    SPLITED_TRANSACTION_ID,
    IS_SETTLED
) VALUES (
    :splitwiseTransactionId,
    :transactionId,
    :friendId,
    :splitAmount,
    :splitedTransactionId,
    0
)
''',
      {
        'splitwiseTransactionId': splitwiseTransactionId,
        'transactionId': transactionId,
        'friendId': friendId,
        'splitAmount': splitAmount,
        'splitedTransactionId': splitedTransactionId,
      },
    );
  }

  /// Splitwise expense id from a create_expense response.
  static String? _splitwiseExpenseId(Map<String, dynamic> response) =>
      response['expenses']?[0]?['id']?.toString() ?? response['id']?.toString();

  /// Records each friend's share of a Splitwise expense against
  /// [transactionId], linked through a zero-amount placeholder transaction.
  /// Friends not mapped in the database are skipped.
  static Future<void> _recordSplitwiseShares({
    required MySqlService service,
    required String splitwiseTransactionId,
    required int transactionId,
    required List<String> splitwiseUserIds,
    required Map<String, double> customAmounts,
    required int epochTime,
    required String? description,
    required String? categoryId,
    required String? subCategoryId,
  }) async {
    final userMapping = await _createSplitwiseToDbMapping(service);
    final dummyTxId = await _insertDummyTransaction(
      service: service,
      epochTime: epochTime,
      description: description,
      categoryId: categoryId,
      subCategoryId: subCategoryId,
    );

    for (final userId in splitwiseUserIds) {
      if (_isCurrentUser(userId)) continue;

      final dbFriendId = userMapping[userId];
      if (dbFriendId == null) continue;

      final splitAmount = customAmounts[userId];
      if (splitAmount == null) {
        throw StateError('Custom amount not found for user $userId');
      }

      await _insertSplitwiseTransaction(
        service: service,
        splitwiseTransactionId: splitwiseTransactionId,
        transactionId: transactionId,
        friendId: dbFriendId,
        splitAmount: splitAmount,
        splitedTransactionId: dummyTxId,
      );
    }
  }

  /// The combined reward cap [capId] is linked to, with the reward rows of
  /// all its linked caps; null when the cap is not part of a combined cap.
  static Future<CombinedRewardCapLimit?> loadCombinedRewardCapLimit(
    MySqlService service,
    int capId,
  ) async {
    final capResult = await service.executeReadQuery('''
SELECT ccr.ID, ccr.NAME, ccr.COMBINED_REWARD_CAP, ccd.BILL_GENERATION_DATE
FROM CreditCardCapDetails cap
INNER JOIN CombinedCreditCardRewardDetails ccr
  ON ccr.ID = cap.COMBINED_REWARD_CAP_ID
INNER JOIN CreditCardDetails ccd ON ccd.CREDIT_CARD_ID = ccr.CREDIT_CARD_ID
WHERE cap.ID = :capId
''', {'capId': capId});
    final capRows = capResult['rows'] as List? ?? const <dynamic>[];
    if (capRows.isEmpty) return null;
    final combined = Map<String, dynamic>.from(capRows.first as Map);
    final combinedId = parseInt(combined['ID'])!;

    // One row per (transaction, cap) as elsewhere, then summed per transaction.
    final rowResult = await service.executeReadQuery('''
SELECT x.TRANSACTION_ID, MAX(x.DATE) AS DATE, SUM(x.REWARDS) AS REWARDS
FROM (
  SELECT cct.TRANSACTION_ID, cct.CAP_ID,
         MAX(t.DATE) AS DATE, MAX(cct.REWARDS) AS REWARDS
  FROM CreditCardTransactions cct
  INNER JOIN CreditCardCapDetails cap ON cap.ID = cct.CAP_ID
  INNER JOIN Transactions t ON t.ID = cct.TRANSACTION_ID
  WHERE cap.COMBINED_REWARD_CAP_ID = :combinedId
  GROUP BY cct.TRANSACTION_ID, cct.CAP_ID
) x
GROUP BY x.TRANSACTION_ID
''', {'combinedId': combinedId});

    return CombinedRewardCapLimit(
      id: combinedId,
      name: combined['NAME']?.toString() ?? '',
      limit: parseDouble(combined['COMBINED_REWARD_CAP']),
      billDay: parseInt(combined['BILL_GENERATION_DATE']),
      rows: [
        for (final row in rowResult['rows'] as List? ?? const <dynamic>[])
          () {
            final map = Map<String, dynamic>.from(row as Map);
            return CombinedCapRewardRow(
              transactionId: parseInt(map['TRANSACTION_ID']) ?? 0,
              dateMs: parseDouble(map['DATE']).toInt(),
              rewards: parseDouble(map['REWARDS']),
            );
          }(),
      ],
    );
  }

  /// Applies the combined reward cap of [capId] (if any) to [calculated]
  /// points of [transactionId]: 0 once the statement's combined limit is
  /// used up, or only what is left of it. Returns the note to store.
  static Future<({int rewards, String? note})> applyCombinedRewardCap({
    required MySqlService service,
    required int transactionId,
    required int capId,
    required int calculated,
  }) async {
    final limit = await loadCombinedRewardCapLimit(service, capId);
    if (limit == null) return (rewards: calculated, note: null);
    final dateResult = await service.executeReadQuery(
      'SELECT DATE FROM Transactions WHERE ID = :id',
      {'id': transactionId},
    );
    final dateRows = dateResult['rows'] as List? ?? const <dynamic>[];
    if (dateRows.isEmpty) return (rewards: calculated, note: null);
    final dateMs =
        parseDouble(Map<String, dynamic>.from(dateRows.first as Map)['DATE'])
            .toInt();
    return limit.apply(
      calculated: calculated,
      transactionId: transactionId,
      dateMs: dateMs,
    );
  }

  static Future<void> createCreditCardTransaction({
    required MySqlService service,
    required int transactionId,
    required String creditCardId,
    required String capId,
    required double amount,
    String? mccCodeId,
    String? mccLocationId,
  }) async {
    final parsedCreditCardId =
        requirePositiveId(creditCardId, name: 'creditCardId');
    final parsedCapId = requirePositiveId(capId, name: 'capId');

    final capRowsResult = await service.executeReadQuery(
      'SELECT CAP_PERCENTAGE, REWARD_PER_AMOUNT FROM CreditCardCapDetails WHERE ID = $parsedCapId',
    );
    final rows = (capRowsResult['rows'] as List? ?? const <dynamic>[]);
    if (rows.isEmpty) {
      print(
        '⚠️ Cap not found for ID $parsedCapId, skipping CreditCardTransactions insert',
      );
      return;
    }

    final rowMap = Map<String, dynamic>.from(rows.first as Map);
    final capPercentage = parseDouble(rowMap['CAP_PERCENTAGE']);
    final rewardPerAmount = parseDouble(rowMap['REWARD_PER_AMOUNT']);
    final capped = await applyCombinedRewardCap(
      service: service,
      transactionId: transactionId,
      capId: parsedCapId,
      calculated: calculateRewardPoints(
        amount: amount,
        capPercentage: capPercentage,
        rewardPerAmount: rewardPerAmount,
      ),
    );
    final rewards = capped.rewards;

    // A selected location decides the MCC; mccCodeId is only a fallback for
    // older transactions that have an MCC but no location.
    final mccLocation = parseOptionalInt(mccLocationId);
    var mccId = parseOptionalInt(mccCodeId);
    if (mccLocation != null) {
      final locationResult = await service.executeReadQuery(
        'SELECT MCC_ID FROM MCCLocationDetails WHERE ID = :id',
        {'id': mccLocation},
      );
      final locationRows = locationResult['rows'] as List? ?? const [];
      if (locationRows.isEmpty) {
        throw ArgumentError('MCC location not found: $mccLocation');
      }
      mccId = parseOptionalInt(
        Map<String, dynamic>.from(locationRows.first as Map)['MCC_ID']
            ?.toString(),
      );
    }

    await service.executeWriteQuery(
      '''
INSERT INTO CreditCardTransactions (
    TRANSACTION_ID,
    CREDIT_CARD_ID,
    CAP_ID,
    REWARDS,
    MCC_ID,
    MCC_LOCATION_ID,
    NOTES
) VALUES (
    :transactionId,
    :creditCardId,
    :capId,
    :rewards,
    :mccId,
    :mccLocationId,
    :notes
)
''',
      {
        'transactionId': transactionId,
        'creditCardId': parsedCreditCardId,
        'capId': parsedCapId,
        'rewards': rewards,
        'mccId': mccId,
        'mccLocationId': mccLocation,
        'notes': capped.note,
      },
    );

    print(
      '✅ Created CreditCardTransactions entry for cap $parsedCapId, rewards: $rewards',
    );
  }

  static Future<_ChargesCategoryIds> _getChargesCategoryIds(
    MySqlService service,
  ) async {
    final catResult =
        await service.executeReadQuery("SELECT ID FROM Category WHERE CATEGORY_NAME = 'Charges' LIMIT 1");
    final catRows = (catResult['rows'] as List? ?? const <dynamic>[]);
    if (catRows.isEmpty) {
      throw StateError('Charges category not found in database');
    }

    final catId = parseInt(Map<String, dynamic>.from(catRows.first as Map)['ID']);
    if (catId == null) {
      throw StateError('Charges category id is invalid');
    }

    final subResult = await service.executeReadQuery(
      "SELECT ID FROM SubCategory WHERE CATEGORY_ID = $catId AND SUB_CATEGORY_NAME = 'Platform Fee' LIMIT 1",
    );
    final subRows = (subResult['rows'] as List? ?? const <dynamic>[]);
    final subId = subRows.isEmpty
        ? null
        : parseInt(Map<String, dynamic>.from(subRows.first as Map)['ID']);

    return _ChargesCategoryIds(categoryId: catId.toString(), subCategoryId: subId?.toString());
  }

  static Future<int> readLastInsertId(MySqlService service) =>
      _readLastInsertId(service);

  static Future<int> _readLastInsertId(MySqlService service) async {
    final result = await service.executeReadQuery('SELECT LAST_INSERT_ID() AS id');
    final rows = (result['rows'] as List? ?? const <dynamic>[]);
    if (rows.isEmpty) {
      throw StateError('Unable to resolve inserted id from MySQL');
    }

    final rowMap = Map<String, dynamic>.from(rows.first as Map);
    final insertedId = parseInt(rowMap['id'] ?? rowMap['ID']);
    if (insertedId == null || insertedId <= 0) {
      throw StateError('Unable to resolve inserted id from MySQL');
    }
    return insertedId;
  }

  static Future<Map<String, dynamic>> _createSplitwiseExpense({
    required double amount,
    required String description,
    required String groupId,
    required List<String> userIds,
    required String splitType,
    required Map<String, double> customAmounts,
    required String date,
    Future<void> Function()? reauthenticate,
  }) async {
    final fields = <String, String>{
      'cost': amount.toString(),
      'description': description,
      'group_id': groupId,
      'currency_code': 'INR',
      'details': 'string',
      'date': DateTime.parse(date).toIso8601String(),
      'split_equally': (splitType == 'equal').toString(),
    };

    if (splitType == 'equal') {
      final totalCents = (amount * 100).round();
      final baseCents = totalCents ~/ userIds.length;
      final remainderCents = totalCents - (baseCents * userIds.length);

      final perUser = <String>[];
      for (var i = 0; i < userIds.length; i++) {
        final cents = baseCents + (i < remainderCents ? 1 : 0);
        perUser.add((cents / 100).toStringAsFixed(2));
      }

      fields['users__0__user_id'] = splitwiseCurrentUserId;
      fields['users__0__paid_share'] = amount.toString();
      final currentUserIndex = userIds.indexOf(splitwiseCurrentUserId);
      if (currentUserIndex != -1) {
        fields['users__0__owed_share'] = perUser[currentUserIndex];
      }

      for (var i = 0; i < userIds.length; i++) {
        final userId = userIds[i];
        if (_isCurrentUser(userId)) {
          continue;
        }
        final userIndex = i + 1;
        fields['users__${userIndex}__user_id'] = userId;
        fields['users__${userIndex}__paid_share'] = '0.00';
        fields['users__${userIndex}__owed_share'] = perUser[i];
      }
    } else {
      var userIndex = 0;
      fields['users__${userIndex}__user_id'] = splitwiseCurrentUserId;
      fields['users__${userIndex}__paid_share'] = amount.toString();
      final currentOwed = customAmounts[splitwiseCurrentUserId] ?? 0;
      fields['users__${userIndex}__owed_share'] = currentOwed.toStringAsFixed(2);
      userIndex++;

      for (final userId in userIds) {
        if (_isCurrentUser(userId)) {
          continue;
        }

        final owedAmount = customAmounts[userId] ?? 0;
        fields['users__${userIndex}__user_id'] = userId;
        fields['users__${userIndex}__paid_share'] = '0.00';
        fields['users__${userIndex}__owed_share'] = owedAmount.toStringAsFixed(2);
        userIndex++;
      }
    }

    final body = fields.entries
        .map((entry) =>
            '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(entry.value)}')
        .join('&');

    final response = await SplitwiseSessionService.instance.post(
      Uri.parse('${splitwiseApiBase}create_expense'),
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: body,
      reauthenticate: reauthenticate ?? missingSplitwiseReauthentication,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
        'Splitwise API failed: ${response.statusCode} - ${response.body}',
      );
    }

    final parsed = jsonDecode(response.body);
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('Unexpected Splitwise response format');
    }

    if (parsed['errors'] is Map && (parsed['errors'] as Map)['base'] != null) {
      throw StateError((parsed['errors'] as Map)['base'].toString());
    }

    return parsed;
  }

  static Future<void> _deleteSplitwiseExpense(
    String splitwiseTransactionId, {
    Future<void> Function()? reauthenticate,
  }) async {
    final response = await SplitwiseSessionService.instance.post(
      Uri.parse('${splitwiseApiBase}delete_expense/$splitwiseTransactionId'),
      reauthenticate: reauthenticate ?? missingSplitwiseReauthentication,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      // Non-blocking to mimic route.ts behavior where old deletion failures are warnings.
      return;
    }
  }

  static bool _isCurrentUser(String userId) {
    return userId.trim() == splitwiseCurrentUserId;
  }
}

class _ParsedAccount {
  const _ParsedAccount({required this.id, required this.type});

  final int id;
  final String type;
}

class _SplitPayload {
  const _SplitPayload({
    required this.customAmounts,
    required this.total,
  });

  final Map<String, double> customAmounts;
  final double total;
}

class _ChargesCategoryIds {
  const _ChargesCategoryIds({
    required this.categoryId,
    required this.subCategoryId,
  });

  final String categoryId;
  final String? subCategoryId;
}

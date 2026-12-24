import 'dart:math' show pow;

import 'package:flutter/foundation.dart' hide Category;
import 'package:finance_app/models/models.dart';
import 'package:finance_app/services/direct_expense_service.dart';
import 'package:finance_app/services/journey_reminder_service.dart';
import 'package:finance_app/services/mysql_service.dart';
import 'package:finance_app/utils/combined_reward_cap.dart';
import 'package:finance_app/utils/linked_charges.dart';
import 'package:finance_app/utils/statement_period.dart';
import 'package:finance_app/utils/statement_reconciliation.dart';
import 'package:finance_app/utils/value_parsing.dart';

class ActiveAccountsResult {
  const ActiveAccountsResult({
    this.bankAccounts = const [],
    this.creditCardAccounts = const [],
    this.investmentAccounts = const [],
  });

  final List<BankAccount> bankAccounts;
  final List<CreditCardAccount> creditCardAccounts;
  final List<InvestmentAccount> investmentAccounts;
}

/// One row of CardDetails; every value is encrypted.
class EncryptedCardDetails {
  const EncryptedCardDetails({
    required this.cardNumber,
    required this.validTo,
    required this.cvv,
    required this.paymentNetwork,
  });

  final String cardNumber;
  final String validTo;
  final String cvv;
  final String paymentNetwork;
}

/// A saved card (credit card, or a bank account's debit card) for the Wallet.
class WalletCard {
  const WalletCard({
    required this.accountName,
    required this.isCredit,
    required this.details,
  });

  final String accountName;
  final bool isCredit;
  final EncryptedCardDetails details;
}

/// DocumentMeta.TYPE values.
abstract final class DocumentType {
  /// A card-like document (ID card, licence, ...): free name / value fields.
  static const card = 1;

  /// A paper document: one field named [paperLinkField] holding its link.
  static const paper = 2;

  static const paperLinkField = 'LINK';
}

/// DocumentDetails.SIDE values: which side of the card a detail is on.
abstract final class DocumentSide {
  static const front = 1;
  static const back = 2;
}

/// One row of DocumentMeta; [name] is encrypted.
class WalletDocument {
  const WalletDocument({
    required this.id,
    required this.name,
    required this.type,
    this.cardWidth,
    this.cardHeight,
    this.cardColor,
  });

  final int id;
  final String name;
  final int type;

  /// Size of a card-type document's card, in percent of the width available
  /// to it; null for papers and for cards saved without a layout.
  final double? cardWidth;
  final double? cardHeight;

  /// Colour of the card as 0xAARRGGBB; null = the default colour.
  final int? cardColor;

  bool get isPaper => type == DocumentType.paper;
}

/// One row of DocumentDetails; [name] and [value] are encrypted.
class EncryptedDocumentField {
  const EncryptedDocumentField({
    required this.name,
    required this.value,
    this.side = DocumentSide.front,
    this.nameX,
    this.nameY,
    this.valueX,
    this.valueY,
    this.nameSize,
    this.valueSize,
  });

  final String name;
  final String value;

  /// A [DocumentSide]: the side of the card this detail is on.
  final int side;

  /// Where the name and the value sit on the document's card, as fractions
  /// (0 to 1) of its width and height; null when no layout was saved.
  final double? nameX;
  final double? nameY;
  final double? valueX;
  final double? valueY;

  /// Text size of the name and of the value on the card (font size on a
  /// 340-wide card; it scales with the card); null = the default sizes.
  final double? nameSize;
  final double? valueSize;
}

/// One row of BankAccountDetails; every value is encrypted.
class EncryptedBankDetails {
  const EncryptedBankDetails({
    required this.accountNumber,
    required this.ifsc,
    required this.branch,
    required this.customerNumber,
  });

  final String accountNumber;
  final String ifsc;
  final String? branch;
  final String? customerNumber;
}

class MonthlyPieChartData {
  const MonthlyPieChartData({
    required this.expenses,
    required this.income,
    required this.investments,
  });

  final List<MonthlyPieChartCategory> expenses;
  final List<MonthlyPieChartCategory> income;
  final List<MonthlyPieChartCategory> investments;
}


class MonthlyPieChartCategory {
  const MonthlyPieChartCategory({
    required this.name,
    required this.amount,
    this.subcategories = const {},
  });

  final String name;
  final double amount;
  final Map<String, double> subcategories;
}

class CreditCardAllTimeTotals {
  const CreditCardAllTimeTotals({required this.charges, required this.income});
  final double charges;
  final double income;
}

class CardRewardTransaction {
  const CardRewardTransaction({
    required this.id,
    required this.date,
    required this.description,
    required this.amount,
    required this.charges,
    required this.rewards,
    required this.calculatedRewards,
    required this.hasRewardRows,
    this.rewardNotes = '',
    this.calculatedNotes = '',
  });

  final String id;
  final String date;
  final String description;
  final double amount;
  final double charges;
  final double rewards;

  /// Points recalculation would store, after the combined reward cap limit.
  final double calculatedRewards;
  final bool hasRewardRows;

  /// CreditCardTransactions.NOTES stored on the transaction's cap rows.
  final String rewardNotes;

  /// Note recalculation would store (combined cap reached), if any.
  final String calculatedNotes;

  double get total => amount + charges;
  bool get rewardsChanged =>
      hasRewardRows && (calculatedRewards - rewards).abs() > 0.001;
}

/// Reward points one transaction earned against one cap.
class CapRewardEntry {
  const CapRewardEntry({
    required this.capId,
    required this.transactionId,
    required this.date,
    required this.amount,
    required this.rewards,
  });

  final String capId;
  final String transactionId;

  /// IST calendar date, 'yyyy-MM-dd'.
  final String date;
  final double amount;
  final double rewards;
}

/// Reward points earned under one cap in one month.
class MonthlyCapRewards {
  const MonthlyCapRewards({
    required this.capId,
    required this.capName,
    required this.points,
    required this.transactions,
  });

  final int? capId;
  final String capName;
  final double points;
  final int transactions;
}

/// A card's reward points and spends for one calendar month (IST).
class MonthlyCardRewards {
  const MonthlyCardRewards({
    required this.month,
    required this.spend,
    required this.caps,
  });

  /// First day of the month.
  final DateTime month;

  /// Expenses paid from the card in the month.
  final double spend;
  final List<MonthlyCapRewards> caps;

  double get points => caps.fold<double>(0, (sum, c) => sum + c.points);
}

class CreditCardDetailData {
  const CreditCardDetailData({
    required this.caps,
    required this.redemptionMethods,
    required this.totalCharges,
    required this.totalIncome,
    this.hasStatementCaps = true,
    this.rewardPoints,
  });

  /// Current reward point balance (CreditCardDetails.CURRENT_REWARD_POINTS);
  /// null when the card has no CreditCardDetails row.
  final double? rewardPoints;
  final List<CreditCardCap> caps;
  final List<RewardRedemptionMethod> redemptionMethods;
  final double totalCharges;
  final double totalIncome;
  final bool hasStatementCaps;
}

class DirectSqlService {
  /// Joins a cap (alias `cccd`) to the combined reward cap it is linked to.
  /// COMBINED_REWARD_CAP_ID decides the link; IS_COMBINED_REWARD_CAP is not
  /// trusted on its own because it can be out of sync with the id.
  static const _combinedCapJoin = '''
LEFT JOIN CombinedCreditCardRewardDetails ccr
  ON ccr.ID = cccd.COMBINED_REWARD_CAP_ID''';
  static const _combinedCapColumns =
      'ccr.ID AS combined_id, ccr.NAME AS combined_name, '
      'ccr.COMBINED_REWARD_CAP AS combined_total';

  static RewardRedemptionMethod _readRedemptionMethod(
      Map<String, dynamic> row) {
    int integer(String column) {
      final value = int.tryParse(row[column].toString());
      if (value == null) {
        throw StateError('Invalid $column in redemption settings.');
      }
      return value;
    }

    final name = row['REDEMPTION_NAME'];
    if (name is! String || name.trim().isEmpty) {
      throw StateError('Invalid redemption name.');
    }
    return RewardRedemptionMethod(
      id: row['ID'].toString(),
      name: name,
      valuePerPoint: integer('VALUE_PER_POINT'),
      charges: integer('CHARGES'),
      maxPercentage: integer('MAX_REDEMPTION_PERCENTAGE'),
    );
  }

  static Future<double> getAvailableCreditCardRewardPoints(
      String creditCardId) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT CURRENT_REWARD_POINTS FROM CreditCardDetails
WHERE CREDIT_CARD_ID = :creditCardId
''', {'creditCardId': id});
    final rows = result['rows'] as List;
    if (rows.length != 1) throw StateError('Credit card details not found.');
    final row = Map<String, dynamic>.from(rows.single as Map);
    final points = double.tryParse(row['CURRENT_REWARD_POINTS'].toString());
    if (points == null || !points.isFinite || points < 0) {
      throw StateError('Invalid available reward points.');
    }
    return points;
  }

  static Future<List<RewardRedemptionMethod>> getRewardRedemptionMethods(
      String creditCardId) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT ID, REDEMPTION_NAME, VALUE_PER_POINT, CHARGES, MAX_REDEMPTION_PERCENTAGE
FROM RewardRedemption WHERE CREDIT_CARD_ID = :creditCardId
ORDER BY REDEMPTION_NAME, ID
''', {'creditCardId': id});
    return (result['rows'] as List)
        .map((row) =>
            _readRedemptionMethod(Map<String, dynamic>.from(row as Map)))
        .toList();
  }

  static Future<void> _runRedemptionTransaction(
          Future<void> Function(SqlTransaction) action) =>
      MySqlService().runTransaction(MySqlConfig.fromDotEnv(), action);

  static Future<void> redeemCreditCardRewards({
    required String creditCardId,
    required RewardRedemptionMethod method,
    required int points,
    required DateTime date,
    Future<void> Function(Future<void> Function(SqlTransaction))
        runTransaction = _runRedemptionTransaction,
  }) async {
    final cardId = int.tryParse(creditCardId);
    final methodId = int.tryParse(method.id);
    if (cardId == null ||
        cardId <= 0 ||
        methodId == null ||
        methodId <= 0 ||
        points <= 0) {
      throw ArgumentError('Invalid credit card, redemption method or points.');
    }
    final now = DateTime.now();
    if (date.isAfter(now) || date.isBefore(DateTime(1900))) {
      throw ArgumentError('Redemption date must be between 1900 and today.');
    }
    await runTransaction((transaction) async {
      final cards = await transaction.read('''
SELECT c.CURRENT_REWARD_POINTS
FROM CreditCardDetails c INNER JOIN Accounts a ON a.ID = c.CREDIT_CARD_ID
WHERE c.CREDIT_CARD_ID = :cardId AND a.ACCOUNT_TYPE = 2 AND a.IS_ACTIVE = 1
FOR UPDATE
''', {'cardId': cardId});
      if (cards.length != 1) {
        throw StateError('Active credit card details not found.');
      }
      final available =
          int.tryParse(cards.single['CURRENT_REWARD_POINTS'].toString());
      if (available == null || available < 0) {
        throw StateError('Invalid available reward points.');
      }
      final methods = await transaction.read('''
SELECT ID, REDEMPTION_NAME, VALUE_PER_POINT, CHARGES, MAX_REDEMPTION_PERCENTAGE
FROM RewardRedemption WHERE ID = :methodId AND CREDIT_CARD_ID = :cardId
FOR UPDATE
''', {'methodId': methodId, 'cardId': cardId});
      if (methods.length != 1) {
        throw StateError('Redemption method not found for this card.');
      }
      final current = _readRedemptionMethod(methods.single);
      if (!current.isStatementRedemption) {
        throw StateError(
            'Only Statement credit redemption is supported currently.');
      }
      if (current.name != method.name ||
          current.valuePerPoint != method.valuePerPoint ||
          current.charges != method.charges ||
          current.maxPercentage != method.maxPercentage) {
        throw StateError(
            'Redemption settings changed. Reload the card and try again.');
      }
      if (current.valuePerPoint <= 0 ||
          current.charges < 0 ||
          current.maxPercentage < 0 ||
          current.maxPercentage > 100) {
        throw StateError(
            'Invalid redemption settings. Update Reward Redemption Setup.');
      }
      final maximum = available * current.maxPercentage ~/ 100;
      if (points > available || points > maximum) {
        throw StateError(
            'You can redeem at most $maximum points from the current balance.');
      }
      final value = BigInt.from(points) * BigInt.from(current.valuePerPoint);
      if (value > BigInt.from(99999999) || current.charges > 99999999) {
        throw StateError(
            'Redemption amount exceeds the transaction amount limit.');
      }
      Future<int> categoryId(String name, int type) async {
        final rows = await transaction.read('''
SELECT ID FROM Category
WHERE LOWER(TRIM(CATEGORY_NAME)) = :name AND CATEGORY_TYPE = :type
''', {'name': name, 'type': type});
        if (rows.length != 1) {
          throw StateError(
              'Exactly one $name category of type $type is required.');
        }
        return int.parse(rows.single['ID'].toString());
      }

      const incomeCategory = 114;
      const incomeSubCategory = 161;
      final incomeCategories = await transaction.read('''
SELECT c.ID
FROM Category c INNER JOIN SubCategory s ON s.CATEGORY_ID = c.ID
WHERE c.ID = :categoryId AND c.CATEGORY_TYPE = 2 AND s.ID = :subCategoryId
''', {'categoryId': incomeCategory, 'subCategoryId': incomeSubCategory});
      if (incomeCategories.length != 1) {
        throw StateError(
            'Income category 114 must exist and contain subcategory 161.');
      }
      final chargesCategory =
          current.charges > 0 ? await categoryId('charges', 1) : null;
      final note =
          'Reward redemption #${current.id}: ${current.name}; $points points; '
          'value per point ${current.valuePerPoint}';
      await transaction.write('''
INSERT INTO Transactions
(AMOUNT, TRANSCATION_TYPE, CATEGORY_ID, SUB_CATEGORY_ID, FROM_ACCOUNT_ID, TO_ACCOUNT_ID, NOTES, DATE)
VALUES (:amount, 2, :categoryId, :subCategoryId, NULL, :cardId, :notes, :date)
''', {
        'amount': value.toInt(),
        'categoryId': incomeCategory,
        'subCategoryId': incomeSubCategory,
        'cardId': cardId,
        'notes': note,
        'date': date.millisecondsSinceEpoch
      });
      if (chargesCategory != null) {
        await transaction.write('''
INSERT INTO Transactions
(AMOUNT, TRANSCATION_TYPE, CATEGORY_ID, FROM_ACCOUNT_ID, TO_ACCOUNT_ID, NOTES, DATE)
VALUES (:amount, 1, :categoryId, :cardId, NULL, :notes, :date)
''', {
          'amount': current.charges,
          'categoryId': chargesCategory,
          'cardId': cardId,
          'notes': 'Charges - $note',
          'date': date.millisecondsSinceEpoch
        });
      }
      await transaction.write('''
UPDATE CreditCardDetails SET CURRENT_REWARD_POINTS = CURRENT_REWARD_POINTS - :points
WHERE CREDIT_CARD_ID = :cardId
''', {'points': points, 'cardId': cardId});
    });
  }

  static Future<CreditCardAllTimeTotals> getAllCreditCardTotals() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT
  COALESCE(SUM(CASE WHEN t.TRANSCATION_TYPE = 1
    AND LOWER(TRIM(c.CATEGORY_NAME)) = 'charges'
    THEN t.AMOUNT ELSE 0 END), 0) AS total_charges,
  COALESCE(SUM(CASE WHEN t.TRANSCATION_TYPE = 2
    THEN t.AMOUNT ELSE 0 END), 0) AS total_income
FROM Transactions t
INNER JOIN Accounts a ON a.ID = CASE
  WHEN t.TRANSCATION_TYPE = 1 THEN t.FROM_ACCOUNT_ID
  WHEN t.TRANSCATION_TYPE = 2 THEN t.TO_ACCOUNT_ID END
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
WHERE a.ACCOUNT_TYPE = 2
''');
    final row =
        Map<String, dynamic>.from((result['rows'] as List).single as Map);
    return CreditCardAllTimeTotals(
      charges: parseDouble(row['total_charges']),
      income: parseDouble(row['total_income']),
    );
  }

  static const _cardChargesFilter =
      "t.TRANSCATION_TYPE = 1 AND t.FROM_ACCOUNT_ID = :creditCardId "
      "AND LOWER(TRIM(c.CATEGORY_NAME)) = 'charges'";
  static const _cardIncomeFilter =
      't.TRANSCATION_TYPE = 2 AND t.TO_ACCOUNT_ID = :creditCardId';

  static Future<List<TransactionModel>> getCreditCardTotalTransactions(
    String creditCardId,
  ) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT t.ID, t.AMOUNT, t.NOTES, t.TRANSCATION_TYPE,
       t.FROM_ACCOUNT_ID, t.TO_ACCOUNT_ID, c.CATEGORY_NAME,
       DATE_FORMAT(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000),
         INTERVAL 330 MINUTE), '%Y-%m-%d') AS transaction_date
FROM Transactions t
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
WHERE ($_cardChargesFilter) OR ($_cardIncomeFilter)
ORDER BY t.DATE DESC, t.ID DESC
''', {'creditCardId': id});
    return (result['rows'] as List).map((row) {
      final data = Map<String, dynamic>.from(row as Map);
      return TransactionModel(
        id: data['ID'].toString(),
        date: data['transaction_date'] as String,
        description: data['NOTES']?.toString() ?? '',
        amount: parseDouble(data['AMOUNT']),
        type: parseDouble(data['TRANSCATION_TYPE']) == 1 ? 'expense' : 'income',
        category: data['CATEGORY_NAME'] as String?,
        fromAccountId: data['FROM_ACCOUNT_ID']?.toString(),
        toAccountId: data['TO_ACCOUNT_ID']?.toString(),
      );
    }).toList();
  }

  /// Every transaction on [creditCardId] dated (IST) from [start] to [end]
  /// inclusive, with its reward points, for statement reconciliation.
  static Future<List<StatementDbTransaction>> getCreditCardStatementTransactions(
    String creditCardId, {
    required DateTime start,
    required DateTime end,
  }) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    const ist = Duration(hours: 5, minutes: 30);
    int istMidnightMs(DateTime day) =>
        DateTime.utc(day.year, day.month, day.day)
            .subtract(ist)
            .millisecondsSinceEpoch;
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT t.ID, t.DATE, t.AMOUNT, t.NOTES, t.TRANSCATION_TYPE,
       t.FROM_ACCOUNT_ID, t.TO_ACCOUNT_ID, c.CATEGORY_NAME,
       fa.ACCOUNT_NAME AS from_account_name,
       ta.ACCOUNT_NAME AS to_account_name,
       (SELECT COALESCE(SUM(cct.REWARDS), 0)
          FROM CreditCardTransactions cct
         WHERE cct.TRANSACTION_ID = t.ID) AS rewards,
       (SELECT GROUP_CONCAT(DISTINCT cct.CAP_ID)
          FROM CreditCardTransactions cct
         WHERE cct.TRANSACTION_ID = t.ID) AS cap_ids
FROM Transactions t
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
LEFT JOIN Accounts fa ON fa.ID = t.FROM_ACCOUNT_ID
LEFT JOIN Accounts ta ON ta.ID = t.TO_ACCOUNT_ID
WHERE (t.FROM_ACCOUNT_ID = :creditCardId OR t.TO_ACCOUNT_ID = :creditCardId)
  AND t.DATE >= :startMs AND t.DATE < :endMs
ORDER BY t.DATE, t.ID
''', {
      'creditCardId': id,
      'startMs': istMidnightMs(start),
      'endMs': istMidnightMs(end.add(const Duration(days: 1))),
    });
    return (result['rows'] as List).map((row) {
      final data = Map<String, dynamic>.from(row as Map);
      final istTime = DateTime.fromMillisecondsSinceEpoch(
              parseDouble(data['DATE']).toInt(),
              isUtc: true)
          .add(ist);
      final rawAmount = parseDouble(data['AMOUNT']);
      // Money into the card: the card is the TO account, or a negative
      // (refund) expense paid from it.
      final isCredit = data['TO_ACCOUNT_ID']?.toString() == '$id' ||
          (data['FROM_ACCOUNT_ID']?.toString() == '$id' && rawAmount < 0);
      final type = _mapTransactionType(data['TRANSCATION_TYPE']);
      final category = data['CATEGORY_NAME']?.toString();
      final notes = data['NOTES']?.toString().trim() ?? '';
      final counterparty = isCredit
          ? data['from_account_name']?.toString()
          : data['to_account_name']?.toString();
      final fallback = type == 'transfer' && counterparty != null
          ? (isCredit ? 'Transfer from $counterparty' : 'Transfer to $counterparty')
          : (category ?? type);
      return StatementDbTransaction(
        id: data['ID'].toString(),
        date: DateTime(istTime.year, istTime.month, istTime.day),
        description: notes.isEmpty ? fallback : notes,
        amount: rawAmount.abs(),
        isCredit: isCredit,
        rewards: parseDouble(data['rewards']),
        type: type,
        category: category,
        capIds: {
          for (final capId in (data['cap_ids']?.toString() ?? '').split(','))
            if (int.tryParse(capId.trim()) != null) int.parse(capId.trim()),
        },
        chargesForId: baseIdFromChargesNote(notes),
      );
    }).toList();
  }

  /// Reward points per calendar month (IST) and cap for [creditCardId],
  /// newest month first, with the month's card spend. Months with spends
  /// but no points are included.
  static Future<List<MonthlyCardRewards>> getCreditCardMonthlyRewards(
      String creditCardId) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    const month = "DATE_FORMAT(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), "
        "INTERVAL 330 MINUTE), '%Y-%m')";
    final points = await service.executeReadQuery('''
SELECT $month AS month, cct.CAP_ID, cccd.CAP_NAME,
       SUM(cct.REWARDS) AS points, COUNT(DISTINCT t.ID) AS txns
FROM CreditCardTransactions cct
JOIN Transactions t ON t.ID = cct.TRANSACTION_ID
LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID
WHERE cct.CREDIT_CARD_ID = :creditCardId
GROUP BY month, cct.CAP_ID, cccd.CAP_NAME
''', {'creditCardId': id});
    final spends = await service.executeReadQuery('''
SELECT $month AS month, SUM(t.AMOUNT) AS spend
FROM Transactions t
WHERE t.TRANSCATION_TYPE = 1 AND t.FROM_ACCOUNT_ID = :creditCardId
GROUP BY month
''', {'creditCardId': id});

    final capsByMonth = <String, List<MonthlyCapRewards>>{};
    for (final row in points['rows'] as List? ?? const <dynamic>[]) {
      final data = Map<String, dynamic>.from(row as Map);
      final capId = parseInt(data['CAP_ID']);
      capsByMonth.putIfAbsent(data['month'].toString(), () => []).add(
            MonthlyCapRewards(
              capId: capId,
              capName: data['CAP_NAME']?.toString() ??
                  (capId == null ? 'No cap' : 'Cap $capId'),
              points: parseDouble(data['points']),
              transactions: parseInt(data['txns']) ?? 0,
            ),
          );
    }
    final spendByMonth = {
      for (final row in spends['rows'] as List? ?? const <dynamic>[])
        Map<String, dynamic>.from(row as Map)['month'].toString():
            parseDouble(Map<String, dynamic>.from(row)['spend']),
    };
    final months = {...capsByMonth.keys, ...spendByMonth.keys}.toList()
      ..sort((a, b) => b.compareTo(a));
    return [
      for (final key in months)
        if (RegExp(r'^\d{4}-\d{2}$').hasMatch(key))
          MonthlyCardRewards(
            month: DateTime(
                int.parse(key.substring(0, 4)), int.parse(key.substring(5))),
            spend: spendByMonth[key] ?? 0,
            caps: (capsByMonth[key] ?? [])
              ..sort((a, b) => b.points.compareTo(a.points)),
          ),
    ];
  }

  /// The reward rows (one per cap) stored for [transactionId].
  static Future<List<TransactionRewardEntry>> getTransactionRewardEntries(
          String transactionId) async =>
      (await getTransactionRewardEntriesFor([transactionId]))[transactionId] ??
      const [];

  /// The reward rows of several transactions, keyed by transaction id.
  /// Transactions without reward rows map to an empty list.
  static Future<Map<String, List<TransactionRewardEntry>>>
      getTransactionRewardEntriesFor(List<String> transactionIds) async {
    final ids = {
      for (final id in transactionIds)
        requirePositiveId(id, name: 'transactionId'),
    };
    final byTransaction = {
      for (final id in ids) '$id': <TransactionRewardEntry>[],
    };
    if (ids.isEmpty) return byTransaction;
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT cct.TRANSACTION_ID, cct.CAP_ID, cct.REWARDS, cccd.CAP_NAME
FROM CreditCardTransactions cct
LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID
WHERE cct.TRANSACTION_ID IN (${ids.join(',')})
ORDER BY cct.TRANSACTION_ID, cct.CAP_ID
''');
    for (final row in result['rows'] as List? ?? const <dynamic>[]) {
      final data = Map<String, dynamic>.from(row as Map);
      final capId = parseInt(data['CAP_ID']);
      byTransaction[data['TRANSACTION_ID'].toString()]?.add(
        TransactionRewardEntry(
          capId: capId,
          capName: data['CAP_NAME']?.toString() ??
              (capId == null ? 'No cap' : 'Cap $capId'),
          rewards: parseDouble(data['REWARDS']),
        ),
      );
    }
    return byTransaction;
  }

  /// Reward caps configured for [creditCardId], base caps first.
  static Future<List<({int id, String name, bool isBase})>>
      getCreditCardCapOptions(String creditCardId) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT ID, CAP_NAME, IS_BASE_REWARD_CAP FROM CreditCardCapDetails
WHERE CREDIT_CARD_ID = :creditCardId
ORDER BY IS_BASE_REWARD_CAP DESC, CAP_NAME, ID
''', {'creditCardId': id});
    return [
      for (final row in result['rows'] as List? ?? const <dynamic>[])
        () {
          final data = Map<String, dynamic>.from(row as Map);
          final capId = parseInt(data['ID'])!;
          return (
            id: capId,
            name: data['CAP_NAME']?.toString() ?? 'Cap $capId',
            isBase: parseDouble(data['IS_BASE_REWARD_CAP']) == 1,
          );
        }(),
    ];
  }

  /// Sets the reward points of [transactionId] per cap ([rewardsByCap]:
  /// cap id -> points). See [setTransactionRewardsBatch].
  static Future<void> setTransactionRewards({
    required String transactionId,
    required String creditCardId,
    required Map<int, double> rewardsByCap,
    String? note,
  }) =>
      setTransactionRewardsBatch(
        creditCardId: creditCardId,
        rewards: {transactionId: rewardsByCap},
        note: note,
      );

  /// Sets reward points for several transactions of [creditCardId] in one
  /// database transaction ([rewards]: transaction id -> cap id -> points).
  /// Existing CreditCardTransactions rows are updated, missing ones inserted;
  /// nothing is written if any transaction or cap does not belong to the
  /// card. The CreditCardTransactions triggers move each difference into
  /// CreditCardDetails.CURRENT_REWARD_POINTS.
  static Future<void> setTransactionRewardsBatch({
    required String creditCardId,
    required Map<String, Map<int, double>> rewards,
    String? note,
  }) async {
    final cardId = requirePositiveId(creditCardId, name: 'creditCardId');
    final work = <int, Map<int, double>>{
      for (final entry in rewards.entries)
        if (entry.value.isNotEmpty)
          requirePositiveId(entry.key, name: 'transactionId'): entry.value,
    };
    if (work.isEmpty) return;
    if (work.values.expand((m) => m.values).any((v) => !v.isFinite)) {
      throw ArgumentError('Reward points must be numbers.');
    }
    final idList = work.keys.join(',');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.inTransaction(() async {
      final owned = await service.executeReadQuery('''
SELECT ID FROM Transactions
WHERE ID IN ($idList) AND (FROM_ACCOUNT_ID = :cardId OR TO_ACCOUNT_ID = :cardId)
''', {'cardId': cardId});
      final ownedIds = {
        for (final row in owned['rows'] as List? ?? const <dynamic>[])
          parseInt(Map<String, dynamic>.from(row as Map)['ID']),
      };
      final foreign = work.keys.where((id) => !ownedIds.contains(id));
      if (foreign.isNotEmpty) {
        throw StateError(
            'Transactions ${foreign.join(', ')} do not belong to this card.');
      }
      final caps = await service.executeReadQuery(
        'SELECT ID FROM CreditCardCapDetails WHERE CREDIT_CARD_ID = :cardId',
        {'cardId': cardId},
      );
      final cardCaps = {
        for (final row in caps['rows'] as List? ?? const <dynamic>[])
          parseInt(Map<String, dynamic>.from(row as Map)['ID']),
      };
      final existing = await service.executeReadQuery(
        'SELECT TRANSACTION_ID, CAP_ID FROM CreditCardTransactions '
        'WHERE TRANSACTION_ID IN ($idList)',
      );
      final existingRows = {
        for (final row in existing['rows'] as List? ?? const <dynamic>[])
          () {
            final data = Map<String, dynamic>.from(row as Map);
            return '${data['TRANSACTION_ID']}:${data['CAP_ID']}';
          }(),
      };
      for (final transaction in work.entries) {
        for (final entry in transaction.value.entries) {
          final params = {
            'id': transaction.key,
            'cardId': cardId,
            'capId': entry.key,
            'rewards': entry.value,
            'notes': note,
          };
          if (existingRows.contains('${transaction.key}:${entry.key}')) {
            await service.executeWriteQuery('''
UPDATE CreditCardTransactions SET REWARDS = :rewards, NOTES = :notes
WHERE TRANSACTION_ID = :id AND CAP_ID = :capId
''', params);
          } else {
            if (!cardCaps.contains(entry.key)) {
              throw StateError(
                  'Cap ${entry.key} does not belong to this card.');
            }
            await service.executeWriteQuery('''
INSERT INTO CreditCardTransactions
  (TRANSACTION_ID, CREDIT_CARD_ID, CAP_ID, REWARDS, MCC_ID, MCC_LOCATION_ID, NOTES)
VALUES (:id, :cardId, :capId, :rewards, NULL, NULL, :notes)
''', params);
          }
        }
      }
    });
  }

  static Future<List<CreditCardAccount>> getCreditCardOverviewAccounts() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT a.ID, a.ACCOUNT_NAME, a.CURRENT_BALANCE, a.IS_ACTIVE, a.IMG,
       ccd.TOTAL_LIMIT, ccd.CURRENT_REWARD_POINTS
FROM Accounts a
LEFT JOIN CreditCardDetails ccd ON ccd.CREDIT_CARD_ID = a.ID
WHERE a.ACCOUNT_TYPE = 2
ORDER BY a.IS_ACTIVE DESC, a.ACCOUNT_NAME, a.ID
''');
    return (result['rows'] as List).map((row) {
      final data = Map<String, dynamic>.from(row as Map);
      final used = parseDouble(data['CURRENT_BALANCE']).abs();
      final limit = parseDouble(data['TOTAL_LIMIT']);
      return CreditCardAccount(
        id: data['ID'].toString(),
        name: data['ACCOUNT_NAME'] as String,
        usedAmount: used,
        totalLimit: limit,
        availableCredit: (limit - used).clamp(0, double.infinity).toDouble(),
        rewardPoints: parseDouble(data['CURRENT_REWARD_POINTS']),
        isActive: parseDouble(data['IS_ACTIVE']) == 1,
        logo: data['IMG'] as String?,
      );
    }).toList();
  }

  static Future<CreditCardDetailData> getCreditCardDetails(
    String creditCardId,
  ) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final params = {'creditCardId': id};
    final totalsResult = await service.executeReadQuery('''
SELECT
  COALESCE(SUM(CASE
    WHEN $_cardChargesFilter
    THEN t.AMOUNT ELSE 0 END), 0) AS total_charges,
  COALESCE(SUM(CASE
    WHEN $_cardIncomeFilter
    THEN t.AMOUNT ELSE 0 END), 0) AS total_income
FROM Transactions t
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
WHERE t.FROM_ACCOUNT_ID = :creditCardId OR t.TO_ACCOUNT_ID = :creditCardId
''', params);
    final totals = Map<String, dynamic>.from(
      (totalsResult['rows'] as List).single as Map,
    );
    // Read configured caps directly so closed cards and cards without a
    // billing date still show all of their cap settings.
    final capResult = await service.executeReadQuery('''
SELECT cccd.ID, cccd.CREDIT_CARD_ID, cccd.CAP_NAME, cccd.CAP_TOTAL_AMOUNT,
       cccd.CAP_PERCENTAGE, cccd.REWARD_PER_AMOUNT, cccd.IS_BASE_REWARD_CAP,
       $_combinedCapColumns
FROM CreditCardCapDetails cccd
$_combinedCapJoin
WHERE cccd.CREDIT_CARD_ID = :creditCardId
ORDER BY cccd.CAP_NAME, cccd.ID
''', params);
    final caps = (capResult['rows'] as List).map((row) {
      final cap = Map<String, dynamic>.from(row as Map);
      final combinedTotal = parseDouble(cap['combined_total']);
      return CreditCardCap(
        id: cap['ID'].toString(),
        creditCardId: cap['CREDIT_CARD_ID'].toString(),
        capName: cap['CAP_NAME'] as String,
        capTotalAmount: parseDouble(cap['CAP_TOTAL_AMOUNT']),
        capPercentage: parseDouble(cap['CAP_PERCENTAGE']),
        rewardPerAmount: _rewardPerAmountOrDefault(cap['REWARD_PER_AMOUNT']),
        isBaseRewardCap: parseDouble(cap['IS_BASE_REWARD_CAP']) == 1,
        combinedRewardCapId: cap['combined_id']?.toString(),
        combinedRewardCapName: cap['combined_name']?.toString() ?? '',
        combinedRewardCapTotal: combinedTotal,
      );
    }).toList();
    final methodsResult = await service.executeReadQuery('''
SELECT ID, REDEMPTION_NAME, VALUE_PER_POINT, CHARGES, MAX_REDEMPTION_PERCENTAGE
FROM RewardRedemption
WHERE CREDIT_CARD_ID = :creditCardId
ORDER BY REDEMPTION_NAME, ID
''', params);
    final methods = (methodsResult['rows'] as List)
        .map((row) => RewardRedemptionMethod.fromJson(
              Map<String, dynamic>.from(row as Map),
            ))
        .toList();
    final pointsResult = await service.executeReadQuery('''
SELECT CURRENT_REWARD_POINTS FROM CreditCardDetails
WHERE CREDIT_CARD_ID = :creditCardId
''', params);
    final pointsRows = pointsResult['rows'] as List? ?? const [];
    final rewardPoints = pointsRows.isEmpty
        ? null
        : parseDouble(Map<String, dynamic>.from(pointsRows.first as Map)[
            'CURRENT_REWARD_POINTS']);
    final statementCaps = await getAllCreditCardCaps(
      creditCardId: creditCardId,
      throwOnError: true,
    );
    final statementCapsById = {for (final cap in statementCaps) cap.id: cap};
    return CreditCardDetailData(
      rewardPoints: rewardPoints,
      caps: caps.map((cap) => statementCapsById[cap.id] ?? cap).toList(),
      hasStatementCaps: statementCaps.isNotEmpty,
      redemptionMethods: methods,
      totalCharges: parseDouble(totals['total_charges']),
      totalIncome: parseDouble(totals['total_income']),
    );
  }

  static Future<void> createRewardRedemption({
    required String creditCardId,
    required String redemptionName,
    required int valuePerPoint,
    required int charges,
    required int maxRedemptionPercentage,
  }) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    final name = redemptionName.trim();
    if (name.isEmpty || name.runes.length > 255) {
      throw ArgumentError('Redemption name must contain 1-255 characters');
    }
    if (valuePerPoint < 0 || valuePerPoint > 2147483647) {
      throw ArgumentError('Value per point must be between 0 and 2147483647');
    }
    if (charges < 0 || charges > 2147483647) {
      throw ArgumentError('Charges must be between 0 and 2147483647');
    }
    if (maxRedemptionPercentage < 0 || maxRedemptionPercentage > 100) {
      throw ArgumentError(
          'Maximum redemption percentage must be between 0 and 100');
    }

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery('''
INSERT INTO RewardRedemption (
  CREDIT_CARD_ID, REDEMPTION_NAME, VALUE_PER_POINT,
  CHARGES, MAX_REDEMPTION_PERCENTAGE
)
VALUES (
  :creditCardId, :redemptionName, :valuePerPoint,
  :charges, :maxRedemptionPercentage
)
''', {
      'creditCardId': id,
      'redemptionName': name,
      'valuePerPoint': valuePerPoint,
      'charges': charges,
      'maxRedemptionPercentage': maxRedemptionPercentage,
    });
  }

  static int _mapAccountType(String accountType) {
    switch (accountType.trim().toLowerCase()) {
      case 'bank':
        return 1;
      case 'credit_card':
      case 'credit card':
        return 2;
      case 'investment':
        return 3;
      default:
        throw ArgumentError('Invalid accountType: $accountType');
    }
  }

  static int _mapCategoryType(String categoryType) {
    switch (categoryType.trim().toLowerCase()) {
      case 'expense':
        return 1;
      case 'income':
        return 2;
      case 'investment':
        return 3;
      default:
        throw ArgumentError('Invalid categoryType: $categoryType');
    }
  }

  static ({double baseRewards, double extraRewards}) calculateRewardBreakdown({
    required double amount,
    required double totalRewards,
    required List<Map<String, dynamic>> baseCaps,
  }) {
    double baseRewards = 0;
    for (final cap in baseCaps) {
      final capPercentage =
          parseDouble(cap['CAP_PERCENTAGE'] ?? cap['capPercentage']);
      final rewardPerAmount =
          parseDouble(cap['REWARD_PER_AMOUNT'] ?? cap['rewardPerAmount']);
      final singleCapRewards = DirectExpenseService.calculateRewardPoints(
        amount: amount,
        capPercentage: capPercentage,
        rewardPerAmount: rewardPerAmount,
      );
      baseRewards += singleCapRewards;
    }

    final extraRewards =
        totalRewards > baseRewards ? totalRewards - baseRewards : 0.0;
    return (baseRewards: baseRewards, extraRewards: extraRewards);
  }

  /// SELECT of Splitwise share rows with friend details, filtered by [where].
  static String _splitwiseDetailsSql(String where, {required String orderBy}) =>
      "SELECT "
      "st.TRANSACTION_ID AS transaction_id, "
      "st.SPLITWISE_TRANSACTION_ID AS splitwise_transaction_id, "
      "st.SPLITED_AMOUNT AS splited_amount, "
      "COALESCE(st.IS_SETTLED, 0) AS is_settled, "
      "sf.ID AS db_friend_id, "
      "sf.SPLITWISE_FRIEND_ID AS splitwise_friend_id, "
      "sf.NAME AS friend_name "
      "FROM SplitwiseTransactions st "
      "JOIN SplitwiseFriends sf ON sf.ID = st.FRIEND_ID "
      "WHERE $where "
      "ORDER BY $orderBy";

  /// One row of [_splitwiseDetailsSql] as the splitwiseDetails map used by
  /// [TransactionModel].
  static Map<String, dynamic> _splitwiseDetailFromRow(
      Map<String, dynamic> row) {
    final splitwiseFriendId = row['splitwise_friend_id']?.toString();
    final dbFriendId = row['db_friend_id']?.toString();
    final friendId = splitwiseFriendId ?? dbFriendId ?? '';
    return {
      'splitwiseTransactionId':
          row['splitwise_transaction_id']?.toString() ?? '',
      'friendId': friendId,
      'userId': friendId,
      'splitwiseUserId': friendId,
      'friendName': row['friend_name']?.toString() ?? '',
      'splitedAmount': parseDouble(row['splited_amount']),
      'isSettled': parseDouble(row['is_settled']) == 1,
    };
  }

  static List<String> _splitwiseUserIds(
          List<Map<String, dynamic>> splitwiseDetails) =>
      splitwiseDetails
          .map((detail) =>
              (detail['splitwiseUserId'] ?? detail['friendId'])?.toString())
          .where((id) => id != null && id.isNotEmpty)
          .cast<String>()
          .toList();

  /// Splits a card transaction's stored [rewards] into base and extra points
  /// (base computed on amount + linked charges from the card's base caps)
  /// and resolves its rewards label.
  static Future<({double base, double extra, String name})>
      _rewardSplitForTransaction({
    required String transactionId,
    required int accountId,
    required double amount,
    required double rewards,
  }) async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final baseCapResult = await service.executeReadQuery(
      "SELECT CAP_PERCENTAGE, REWARD_PER_AMOUNT "
      "FROM CreditCardCapDetails "
      "WHERE CREDIT_CARD_ID = $accountId AND IS_BASE_REWARD_CAP = 1",
    );
    final baseCaps = (baseCapResult['rows'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
    final breakdown = calculateRewardBreakdown(
      amount:
          amount + await _linkedChargesForTransaction(service, transactionId),
      totalRewards: rewards,
      baseCaps: baseCaps,
    );
    final name = await _resolveRewardsNameForTransaction(
      service: service,
      transactionId: transactionId,
      accountId: accountId,
      baseCaps: baseCaps,
    );
    return (
      base: breakdown.baseRewards,
      extra: breakdown.extraRewards,
      name: name,
    );
  }

  static Future<double> _linkedChargesForTransaction(
    MySqlService service,
    String transactionId,
  ) async {
    final id = int.tryParse(transactionId);
    if (id == null) return 0;
    final result = await service.executeReadQuery(
      "SELECT COALESCE(SUM(AMOUNT), 0) AS total FROM Transactions "
      "WHERE NOTES = '${chargesNote(id)}'",
    );
    final rows = result['rows'] as List? ?? const <dynamic>[];
    if (rows.isEmpty) return 0;
    return parseDouble(Map<String, dynamic>.from(rows.first as Map)['total']);
  }

  static Future<String> _resolveRewardsNameForTransaction({
    required MySqlService service,
    required String transactionId,
    required int accountId,
    required List<Map<String, dynamic>> baseCaps,
  }) async {
    if (baseCaps.isEmpty) {
      return '';
    }

    final baseCapPercentage = parseDouble(
        baseCaps.first['CAP_PERCENTAGE'] ?? baseCaps.first['capPercentage']);
    if (baseCapPercentage <= 0) {
      return '';
    }

    final capQuery = "SELECT cccd.CAP_PERCENTAGE "
        "FROM CreditCardTransactions cct "
        "LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID "
        "WHERE cct.TRANSACTION_ID = $transactionId AND cct.CREDIT_CARD_ID = $accountId "
        "LIMIT 1";
    final capResult = await service.executeReadQuery(capQuery);
    final capRows = (capResult['rows'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();

    if (capRows.isEmpty) {
      return '';
    }

    final currentCapPercentage = parseDouble(
        capRows.first['CAP_PERCENTAGE'] ?? capRows.first['capPercentage']);
    final ratio = currentCapPercentage / baseCapPercentage;
    if (ratio <= 0) {
      return '';
    }

    final normalizedRatio = ratio == ratio.roundToDouble()
        ? ratio.round().toString()
        : ratio
            .toStringAsFixed(2)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
    return '${normalizedRatio}x';
  }

  static int _monthToNumber(String month) {
    final normalized = month.trim().toLowerCase();
    switch (normalized) {
      case '1':
      case '01':
      case 'jan':
      case 'january':
        return 1;
      case '2':
      case '02':
      case 'feb':
      case 'february':
        return 2;
      case '3':
      case '03':
      case 'mar':
      case 'march':
        return 3;
      case '4':
      case '04':
      case 'apr':
      case 'april':
        return 4;
      case '5':
      case '05':
      case 'may':
        return 5;
      case '6':
      case '06':
      case 'jun':
      case 'june':
        return 6;
      case '7':
      case '07':
      case 'jul':
      case 'july':
        return 7;
      case '8':
      case '08':
      case 'aug':
      case 'august':
        return 8;
      case '9':
      case '09':
      case 'sep':
      case 'sept':
      case 'september':
        return 9;
      case '10':
      case 'oct':
      case 'october':
        return 10;
      case '11':
      case 'nov':
      case 'november':
        return 11;
      case '12':
      case 'dec':
      case 'december':
        return 12;
      default:
        throw FormatException('Invalid month value: $month');
    }
  }

  static ({int fromTimestamp, int toTimestamp}) _getMonthRangeTimestamps(
      String month, String year) {
    final monthNumber = _monthToNumber(month);
    final yearNumber = int.tryParse(year);
    if (yearNumber == null || yearNumber < 1970) {
      throw FormatException('Invalid year value: $year');
    }

    final startOfMonth = DateTime(yearNumber, monthNumber, 1);
    final startOfNextMonth = monthNumber == 12
        ? DateTime(yearNumber + 1, 1, 1)
        : DateTime(yearNumber, monthNumber + 1, 1);

    // DATE is stored as epoch in bigint; use inclusive end-of-month range.
    final fromTimestamp = startOfMonth.millisecondsSinceEpoch;
    final toTimestamp = startOfNextMonth.millisecondsSinceEpoch - 1;
    return (fromTimestamp: fromTimestamp, toTimestamp: toTimestamp);
  }

  static Future<MonthlyPieChartData> getMonthlyPieChartData(
    String month,
    String year,
  ) async {
    final range = _getMonthRangeTimestamps(month, year);
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    Future<List<MonthlyPieChartCategory>> getCategoryTotals(int type) async {
      final splitwiseJoin = type == 1
          ? "LEFT JOIN ("
              "SELECT TRANSACTION_ID, SUM(SPLITED_AMOUNT) AS total_split "
              "FROM SplitwiseTransactions "
              "WHERE COALESCE(IS_SETTLED, 0) = 0 "
              "GROUP BY TRANSACTION_ID"
              ") st ON st.TRANSACTION_ID = t.ID "
          : '';
      final amountExpression =
          type == 1 ? 't.AMOUNT - COALESCE(st.total_split, 0)' : 't.AMOUNT';
      final sql = "SELECT "
          "COALESCE(c.CATEGORY_NAME, 'Uncategorized') AS category_name, "
          "COALESCE(s.SUB_CATEGORY_NAME, 'Uncategorized') AS subcategory_name, "
          "SUM($amountExpression) AS total_amount "
          "FROM Transactions t "
          "LEFT JOIN Category c ON c.ID = t.CATEGORY_ID "
          "LEFT JOIN SubCategory s ON s.ID = t.SUB_CATEGORY_ID "
          "$splitwiseJoin"
          "WHERE t.TRANSCATION_TYPE = $type "
          "AND t.DATE >= ${range.fromTimestamp} "
          "AND t.DATE <= ${range.toTimestamp} "
          "GROUP BY c.CATEGORY_NAME, s.SUB_CATEGORY_NAME "
          "HAVING SUM($amountExpression) <> 0 "
          "ORDER BY total_amount DESC";
      final result = await service.executeReadQuery(sql);
      final categories = <String, Map<String, double>>{};
      for (final row in result['rows'] as List? ?? []) {
        final values = Map<String, dynamic>.from(row as Map);
        final category = values['category_name']?.toString() ?? 'Uncategorized';
        final subcategory =
            values['subcategory_name']?.toString() ?? 'Uncategorized';
        categories.putIfAbsent(
                category, () => <String, double>{})[subcategory] =
            parseDouble(values['total_amount']);
      }
      return categories.entries
          .map((entry) => MonthlyPieChartCategory(
                name: entry.key,
                amount: entry.value.values.fold(0, (sum, value) => sum + value),
                subcategories: entry.value,
              ))
          .toList();
    }

    final investmentSql = "SELECT "
        "COALESCE(a.ACCOUNT_NAME, 'Uncategorized') AS account_name, "
        "SUM(t.AMOUNT) AS total_amount "
        "FROM Transactions t "
        "LEFT JOIN Accounts a ON a.ID = t.TO_ACCOUNT_ID "
        "WHERE t.TRANSCATION_TYPE = 4 "
        "AND t.DATE >= ${range.fromTimestamp} "
        "AND t.DATE <= ${range.toTimestamp} "
        "GROUP BY a.ACCOUNT_NAME "
        "HAVING SUM(t.AMOUNT) <> 0 "
        "ORDER BY total_amount DESC";

    final expenses = await getCategoryTotals(1);
    final income = await getCategoryTotals(2);
    final investmentRows = await service.executeReadQuery(investmentSql);
    final investments = (investmentRows['rows'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .map((row) => MonthlyPieChartCategory(
              name: row['account_name']?.toString() ?? 'Uncategorized',
              amount: parseDouble(row['total_amount']),
            ))
        .toList();

    return MonthlyPieChartData(
      expenses: expenses,
      income: income,
      investments: investments,
    );
  }

  static String _mapTransactionType(dynamic value) {
    final typeValue = int.tryParse(value?.toString() ?? '') ?? 0;
    switch (typeValue) {
      case 1:
        return 'expense';
      case 2:
        return 'income';
      case 3:
        return 'transfer';
      case 4:
        return 'investment';
      default:
        return 'unknown';
    }
  }

  static Future<void> addIncomeTransaction({
    required double amount,
    required String accountId,
    required String categoryId,
    String? subCategoryId,
    required String notes,
    DateTime? date,
  }) async {
    final sql = '''
INSERT INTO Transactions (
    AMOUNT,
    TRANSCATION_TYPE,
    CATEGORY_ID,
    SUB_CATEGORY_ID,
    FROM_ACCOUNT_ID,
    TO_ACCOUNT_ID,
    NOTES,
    DATE
)
VALUES (
    :amount,
    :transactionType,
    :categoryId,
    :subCategoryId,
    NULL,
    :toAccountId,
    :notes,
    :date
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final parsedAccountId = int.tryParse(accountId);
    if (parsedAccountId == null) {
      throw ArgumentError('Invalid accountId: $accountId');
    }

    final parsedCategoryId = int.tryParse(categoryId);
    if (parsedCategoryId == null) {
      throw ArgumentError('Invalid categoryId: $categoryId');
    }

    final parsedSubCategoryId =
        subCategoryId == null || subCategoryId.trim().isEmpty
            ? null
            : int.tryParse(subCategoryId);
    if (subCategoryId != null &&
        subCategoryId.trim().isNotEmpty &&
        parsedSubCategoryId == null) {
      throw ArgumentError('Invalid subCategoryId: $subCategoryId');
    }

    final params = <String, dynamic>{
      'amount': amount,
      'transactionType': 2,
      'categoryId': parsedCategoryId,
      'subCategoryId': parsedSubCategoryId,
      'toAccountId': parsedAccountId,
      'notes': notes.trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery(sql, params);
  }

  /// Saves a salary with its PF contribution, all in one transaction:
  /// - income of [netAmount] + [pfAmount] into the bank account,
  /// - investment of [pfAmount] from that bank account into the PF account,
  /// - PF's InvestmentAccountDetails.CURRENT_VALUE raised by [pfAmount].
  ///
  /// The bank balance moves by [netAmount] (what was actually credited).
  /// TOTAL_INVESTED is recalculated by the Transactions trigger, which only
  /// UPDATEs, so the details row is upserted before the investment insert.
  static Future<void> addSalaryWithPf({
    required double netAmount,
    required double pfAmount,
    required String accountId,
    required String pfAccountId,
    required String categoryId,
    String? subCategoryId,
    required String notes,
    DateTime? date,
  }) async {
    final parsedAccountId = int.tryParse(accountId);
    if (parsedAccountId == null) {
      throw ArgumentError('Invalid accountId: $accountId');
    }
    final parsedPfAccountId = int.tryParse(pfAccountId);
    if (parsedPfAccountId == null) {
      throw ArgumentError('Invalid PF account id: $pfAccountId');
    }
    final parsedCategoryId = int.tryParse(categoryId);
    if (parsedCategoryId == null) {
      throw ArgumentError('Invalid categoryId: $categoryId');
    }
    final trimmedSub = subCategoryId?.trim() ?? '';
    final parsedSubCategoryId = trimmedSub.isEmpty ? null : int.tryParse(trimmedSub);
    if (trimmedSub.isNotEmpty && parsedSubCategoryId == null) {
      throw ArgumentError('Invalid subCategoryId: $subCategoryId');
    }
    if (pfAmount <= 0) {
      throw ArgumentError('PF amount must be greater than 0');
    }

    final dateMs = (date ?? DateTime.now()).millisecondsSinceEpoch;
    final trimmedNotes = notes.trim();

    await MySqlService().runTransaction(MySqlConfig.fromDotEnv(),
        (transaction) async {
      await transaction.write('''
INSERT INTO Transactions (
    AMOUNT, TRANSCATION_TYPE, CATEGORY_ID, SUB_CATEGORY_ID,
    FROM_ACCOUNT_ID, TO_ACCOUNT_ID, NOTES, DATE
)
VALUES (:amount, 2, :categoryId, :subCategoryId, NULL, :toAccountId, :notes, :date)
''', {
        'amount': netAmount + pfAmount,
        'categoryId': parsedCategoryId,
        'subCategoryId': parsedSubCategoryId,
        'toAccountId': parsedAccountId,
        'notes': trimmedNotes,
        'date': dateMs,
      });

      await transaction.write('''
INSERT INTO InvestmentAccountDetails (
    INVESTMENT_ACCOUNT_ID, CURRENT_VALUE, CREATED_DATE
)
VALUES (:pfAccountId, :amount, :createdDate)
ON DUPLICATE KEY UPDATE
    CURRENT_VALUE = COALESCE(CURRENT_VALUE, 0) + VALUES(CURRENT_VALUE),
    CREATED_DATE = COALESCE(CREATED_DATE, VALUES(CREATED_DATE))
''', {
        'pfAccountId': parsedPfAccountId,
        'amount': pfAmount,
        'createdDate': dateMs,
      });

      await transaction.write('''
INSERT INTO Transactions (
    AMOUNT, TRANSCATION_TYPE, CATEGORY_ID, SUB_CATEGORY_ID,
    FROM_ACCOUNT_ID, TO_ACCOUNT_ID, NOTES, DATE
)
VALUES (:amount, 4, NULL, NULL, :fromAccountId, :pfAccountId, :notes, :date)
''', {
        'amount': pfAmount,
        'fromAccountId': parsedAccountId,
        'pfAccountId': parsedPfAccountId,
        'notes': trimmedNotes.isEmpty ? 'PF' : 'PF - $trimmedNotes',
        'date': dateMs,
      });
    });
  }

  static Future<void> createAccount({
    required String accountName,
    required String accountType,
    required double initialBalance,
    double? totalLimit,
    int? billGenerationDate,
  }) async {
    final accountTypeValue = _mapAccountType(accountType);
    final trimmedName = accountName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('accountName cannot be empty');
    }

    final isCreditCard = accountTypeValue == 2;
    final currentBalance = initialBalance;
    final initialBalanceValue =
        isCreditCard ? (totalLimit ?? 0) : initialBalance;

    if (isCreditCard) {
      if (totalLimit == null || totalLimit <= 0) {
        throw ArgumentError('Credit card total limit must be greater than 0');
      }
      if (billGenerationDate == null ||
          billGenerationDate < 1 ||
          billGenerationDate > 31) {
        throw ArgumentError('Bill generation day must be between 1 and 31');
      }
      // Caps, rewards and statement cycles all hang off CreditCardDetails
      // (CreditCardCapDetails has an FK to it), so create both rows together.
      await MySqlService().runTransaction(MySqlConfig.fromDotEnv(),
          (transaction) async {
        await transaction.write('''
INSERT INTO Accounts (
    ACCOUNT_NAME, CURRENT_BALANCE, INITIAL_BALANCE, ACCOUNT_TYPE, IS_ACTIVE
)
VALUES (:accountName, :currentBalance, :initialBalance, 2, 1)
''', {
          'accountName': trimmedName,
          'currentBalance': currentBalance,
          'initialBalance': initialBalanceValue,
        });
        await transaction.write('''
INSERT INTO CreditCardDetails (
    CREDIT_CARD_ID, TOTAL_LIMIT, CURRENT_REWARD_POINTS,
    BILL_GENERATION_DATE, CREATED_DATE
)
VALUES (LAST_INSERT_ID(), :totalLimit, 0, :billGenerationDate, :createdDate)
''', {
          'totalLimit': totalLimit,
          'billGenerationDate': billGenerationDate,
          'createdDate': DateTime.now().millisecondsSinceEpoch,
        });
      });
      return;
    }

    if (accountTypeValue == 3) {
      // The Transactions triggers only UPDATE InvestmentAccountDetails, so the
      // row must exist before the first investment or its total is lost.
      await MySqlService().runTransaction(MySqlConfig.fromDotEnv(),
          (transaction) async {
        await transaction.write('''
INSERT INTO Accounts (
    ACCOUNT_NAME, CURRENT_BALANCE, INITIAL_BALANCE, ACCOUNT_TYPE, IS_ACTIVE
)
VALUES (:accountName, :currentBalance, :initialBalance, 3, 1)
''', {
          'accountName': trimmedName,
          'currentBalance': currentBalance,
          'initialBalance': initialBalanceValue,
        });
        await transaction.write('''
INSERT INTO InvestmentAccountDetails (
    INVESTMENT_ACCOUNT_ID, TOTAL_INVESTED, TOTAL_WITHDRAW,
    CURRENT_VALUE, CREATED_DATE
)
VALUES (LAST_INSERT_ID(), :initialBalance, 0, :initialBalance, :createdDate)
''', {
          'initialBalance': initialBalance,
          'createdDate': DateTime.now().millisecondsSinceEpoch,
        });
      });
      return;
    }

    final sql = '''
INSERT INTO Accounts (
    ACCOUNT_NAME,
    CURRENT_BALANCE,
    INITIAL_BALANCE,
    ACCOUNT_TYPE,
    IS_ACTIVE
)
VALUES (
    :accountName,
    :currentBalance,
    :initialBalance,
    :accountType,
    1
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'accountName': trimmedName,
      'currentBalance': currentBalance,
      'initialBalance': initialBalanceValue,
      'accountType': accountTypeValue,
    };

    await service.executeWriteQuery(sql, params);
  }

  static Future<void> createCategory({
    required String categoryName,
    required String categoryType,
    double budget = 0,
  }) async {
    final categoryTypeValue = _mapCategoryType(categoryType);
    final trimmedName = categoryName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('categoryName cannot be empty');
    }

    final sql = '''
INSERT INTO Category (
    CATEGORY_NAME,
    CATEGORY_TYPE,
    BUDGET
)
VALUES (
    :categoryName,
    :categoryType,
    :budget
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'categoryName': trimmedName,
      'categoryType': categoryTypeValue,
      'budget': budget,
    };

    await service.executeWriteQuery(sql, params);
  }

  static Future<void> createSubcategory({
    required int categoryId,
    required String subCategoryName,
    double budget = 0,
  }) async {
    if (categoryId <= 0) {
      throw ArgumentError('Invalid categoryId: $categoryId');
    }

    final trimmedName = subCategoryName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('subCategoryName cannot be empty');
    }

    final sql = '''
INSERT INTO SubCategory (
    CATEGORY_ID,
    SUB_CATEGORY_NAME,
    BUDGET
)
VALUES (
    :categoryId,
    :subCategoryName,
    :budget
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'categoryId': categoryId,
      'subCategoryName': trimmedName,
      'budget': budget,
    };

    await service.executeWriteQuery(sql, params);
  }

  /// REWARD_PER_AMOUNT of a cap row, or 100 (plain percentage) when unset.
  static double _rewardPerAmountOrDefault(Object? value) {
    final parsed = parseDouble(value);
    return parsed > 0 ? parsed : DirectExpenseService.defaultRewardPerAmount;
  }

  static Future<void> createCreditCardCap({
    required String creditCardId,
    required String capName,
    required double capTotalAmount,
    required double capPercentage,
    double rewardPerAmount = DirectExpenseService.defaultRewardPerAmount,
    bool isBaseRewardCap = false,
    String? combinedRewardCapId,
  }) async {
    final parsedCreditCardId =
        requirePositiveId(creditCardId, name: 'creditCardId');
    final trimmedName = capName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('capName cannot be empty');
    }
    final parsedCombinedId = combinedRewardCapId == null
        ? null
        : requirePositiveId(combinedRewardCapId, name: 'combinedRewardCapId');

    const sql = '''
INSERT INTO CreditCardCapDetails (
    CREDIT_CARD_ID,
    CAP_NAME,
    CAP_TOTAL_AMOUNT,
    CAP_PERCENTAGE,
    REWARD_PER_AMOUNT,
    IS_BASE_REWARD_CAP,
    IS_COMBINED_REWARD_CAP,
    COMBINED_REWARD_CAP_ID
)
VALUES (
    :creditCardId,
    :capName,
    :capTotalAmount,
    :capPercentage,
    :rewardPerAmount,
    :isBaseRewardCap,
    :isCombinedRewardCap,
    :combinedRewardCapId
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final details = await service.executeReadQuery(
      'SELECT 1 FROM CreditCardDetails WHERE CREDIT_CARD_ID = :creditCardId',
      {'creditCardId': parsedCreditCardId},
    );
    if ((details['rows'] as List).isEmpty) {
      throw StateError(
          'This card has no credit card details (limit / bill date) set up. '
          'Add its CreditCardDetails record before adding caps.');
    }

    if (parsedCombinedId != null) {
      final combined = await service.executeReadQuery(
        'SELECT 1 FROM CombinedCreditCardRewardDetails '
        'WHERE ID = :id AND CREDIT_CARD_ID = :creditCardId',
        {'id': parsedCombinedId, 'creditCardId': parsedCreditCardId},
      );
      if ((combined['rows'] as List).isEmpty) {
        throw StateError(
            'The selected combined reward cap does not belong to this card.');
      }
    }

    await service.executeWriteQuery(sql, {
      'creditCardId': parsedCreditCardId,
      'capName': trimmedName,
      'capTotalAmount': capTotalAmount,
      'capPercentage': capPercentage,
      'rewardPerAmount': rewardPerAmount,
      'isBaseRewardCap': isBaseRewardCap ? 1 : 0,
      'isCombinedRewardCap': parsedCombinedId == null ? 0 : 1,
      'combinedRewardCapId': parsedCombinedId,
    });
  }

  static Future<void> createCombinedRewardCap({
    required String creditCardId,
    required String name,
    required int combinedRewardCap,
  }) async {
    final parsedCreditCardId =
        requirePositiveId(creditCardId, name: 'creditCardId');
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('name cannot be empty');
    }
    if (combinedRewardCap <= 0) {
      throw ArgumentError('Combined reward cap must be greater than 0');
    }

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());

    final details = await service.executeReadQuery(
      'SELECT 1 FROM CreditCardDetails WHERE CREDIT_CARD_ID = :creditCardId',
      {'creditCardId': parsedCreditCardId},
    );
    if ((details['rows'] as List).isEmpty) {
      throw StateError(
          'This card has no credit card details (limit / bill date) set up. '
          'Add its CreditCardDetails record before adding combined caps.');
    }

    await service.executeWriteQuery('''
INSERT INTO CombinedCreditCardRewardDetails (
    CREDIT_CARD_ID, NAME, COMBINED_REWARD_CAP
)
VALUES (:creditCardId, :name, :combinedRewardCap)
''', {
      'creditCardId': parsedCreditCardId,
      'name': trimmedName,
      'combinedRewardCap': combinedRewardCap,
    });
  }

  static Future<List<CombinedRewardCap>> getCombinedRewardCaps(
      String creditCardId) async {
    final parsedCreditCardId =
        requirePositiveId(creditCardId, name: 'creditCardId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT ID, CREDIT_CARD_ID, NAME, COMBINED_REWARD_CAP
FROM CombinedCreditCardRewardDetails
WHERE CREDIT_CARD_ID = :creditCardId
ORDER BY NAME, ID
''', {'creditCardId': parsedCreditCardId});
    return (result['rows'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .map((row) => CombinedRewardCap(
              id: row['ID'].toString(),
              creditCardId: row['CREDIT_CARD_ID'].toString(),
              name: row['NAME']?.toString() ?? '',
              combinedRewardCap: parseDouble(row['COMBINED_REWARD_CAP']),
            ))
        .toList();
  }

  static Future<void> createMCCCode({
    required int mccCode,
    required String name,
  }) async {
    if (mccCode <= 0) {
      throw ArgumentError('Invalid mccCode: $mccCode');
    }

    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('name cannot be empty');
    }

    final sql = '''
INSERT INTO MCCCodeDetails (
    MCC_CODE,
    NAME
)
VALUES (
    :mccCode,
    :name
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'mccCode': mccCode,
      'name': trimmedName,
    };

    await service.executeWriteQuery(sql, params);
  }

  static Future<void> updateMCCCode({
    required int id,
    required int mccCode,
    required String name,
  }) async {
    if (id <= 0) {
      throw ArgumentError('Invalid id: $id');
    }
    if (mccCode <= 0) {
      throw ArgumentError('Invalid mccCode: $mccCode');
    }

    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('name cannot be empty');
    }

    final sql = '''
UPDATE MCCCodeDetails
SET
    MCC_CODE = :mccCode,
    NAME = :name
WHERE ID = :id
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'id': id,
      'mccCode': mccCode,
      'name': trimmedName,
    };

    await service.executeWriteQuery(sql, params);
  }

  static Future<List<Map<String, dynamic>>> getAllMCCCodes() async {
    const sql = '''
SELECT 
    ID as id,
    MCC_CODE as mcc_code,
    NAME as name
FROM MCCCodeDetails
ORDER BY MCC_CODE ASC
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final results = await service.executeReadQuery(sql);
    final rows = (results['rows'] as List? ?? []);

    return rows.map((row) => Map<String, dynamic>.from(row as Map)).toList();
  }

  static Future<void> deleteMCCCode(int id) async {
    if (id <= 0) {
      throw ArgumentError('Invalid id: $id');
    }

    final sql = 'DELETE FROM MCCCodeDetails WHERE ID = :id';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    await service.executeWriteQuery(sql, {'id': id});
  }

  /// All IRCTC bookings with their passengers, ordered by journey.
  static Future<List<IrctcBooking>> getIrctcBookings() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT
    b.PNR, b.PURPOSE, b.BOOKING_DATE, b.JOURNEY_DATE,
    b.EXPENSE_TRANSCATION_ID, b.TRAIN_NO, b.TRAIN_NAME,
    b.DEPARTURE_STN, b.DEPARTURE_TIME, b.ARRIVAL_STN, b.ARRIVAL_TIME,
    b.CHART_PREPARED,
    p.ID AS PASSENGER_ID, p.PASSENGER_NAME, p.STATUS, p.COACH, p.SEAT_NUMBER,
    p.BERTH_TYPE
FROM IRCTCPNRDetails b
LEFT JOIN PNRDetails p ON p.PNR = b.PNR
ORDER BY COALESCE(b.DEPARTURE_TIME, b.JOURNEY_DATE), b.PNR, p.ID
''');

    DateTime? epoch(dynamic v) {
      if (v == null) return null;
      final ms = parseDouble(v).round();
      return ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
    }

    String? text(dynamic v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    final bookings = <String, IrctcBooking>{};
    final passengers = <String, List<PnrPassenger>>{};
    for (final row in result['rows'] as List? ?? const []) {
      final map = Map<String, dynamic>.from(row as Map);
      final pnr = map['PNR'].toString();
      bookings.putIfAbsent(pnr, () {
        final trainNo = map['TRAIN_NO'];
        return IrctcBooking(
          pnr: pnr,
          purpose: text(map['PURPOSE']),
          bookingDate: epoch(map['BOOKING_DATE']),
          journeyDate: epoch(map['JOURNEY_DATE']),
          expenseTransactionId: text(map['EXPENSE_TRANSCATION_ID']),
          trainNo: trainNo == null ? null : parseDouble(trainNo).round(),
          trainName: text(map['TRAIN_NAME']),
          departureStation: text(map['DEPARTURE_STN']),
          departureTime: epoch(map['DEPARTURE_TIME']),
          arrivalStation: text(map['ARRIVAL_STN']),
          arrivalTime: epoch(map['ARRIVAL_TIME']),
          chartPrepared: parseDouble(map['CHART_PREPARED']).round() == 1,
        );
      });
      final list = passengers.putIfAbsent(pnr, () => []);
      if (map['PASSENGER_ID'] != null) {
        list.add(PnrPassenger(
          id: map['PASSENGER_ID'].toString(),
          name: map['PASSENGER_NAME']?.toString() ?? '',
          status: map['STATUS']?.toString() ?? '',
          coach: text(map['COACH']),
          seatNumber: text(map['SEAT_NUMBER']),
          berthType: text(map['BERTH_TYPE']),
        ));
      }
    }

    return bookings.values
        .map((b) => IrctcBooking(
              pnr: b.pnr,
              purpose: b.purpose,
              bookingDate: b.bookingDate,
              journeyDate: b.journeyDate,
              expenseTransactionId: b.expenseTransactionId,
              trainNo: b.trainNo,
              trainName: b.trainName,
              departureStation: b.departureStation,
              departureTime: b.departureTime,
              arrivalStation: b.arrivalStation,
              arrivalTime: b.arrivalTime,
              chartPrepared: b.chartPrepared,
              passengers: passengers[b.pnr] ?? const [],
            ))
        .toList();
  }

  static Future<bool> irctcBookingExists(String pnr) async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery(
      'SELECT 1 FROM IRCTCPNRDetails WHERE PNR = :pnr LIMIT 1',
      {'pnr': pnr.trim()},
    );
    return (result['rows'] as List? ?? const []).isNotEmpty;
  }

  static Future<IrctcBooking?> getIrctcBookingByPnr(String pnr) async {
    final bookings = await getIrctcBookings();
    for (final b in bookings) {
      if (b.pnr == pnr.trim()) return b;
    }
    return null;
  }

  /// Inserts a booking and its passengers, or, when [originalPnr] is given,
  /// updates that booking (PNR may change) and replaces its passengers.
  static Future<void> saveIrctcBooking(
    IrctcBooking booking, {
    String? originalPnr,
  }) async {
    final pnr = booking.pnr.trim();
    if (pnr.isEmpty) {
      throw ArgumentError('PNR is required');
    }
    int? ms(DateTime? d) => d?.millisecondsSinceEpoch;
    String? text(String? v) {
      final t = v?.trim() ?? '';
      return t.isEmpty ? null : t;
    }

    final params = <String, dynamic>{
      'pnr': pnr,
      'purpose': text(booking.purpose),
      'bookingDate': ms(booking.bookingDate),
      'journeyDate': ms(booking.journeyDate),
      'expenseTxnId': parseOptionalInt(booking.expenseTransactionId),
      'trainNo': booking.trainNo,
      'trainName': text(booking.trainName),
      'departureStn': text(booking.departureStation),
      'departureTime': ms(booking.departureTime),
      'arrivalStn': text(booking.arrivalStation),
      'arrivalTime': ms(booking.arrivalTime),
      'chartPrepared': booking.chartPrepared ? 1 : 0,
    };

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.inTransaction(() async {
      if (originalPnr == null) {
        await service.executeWriteQuery('''
INSERT INTO IRCTCPNRDetails (
    PNR, PURPOSE, BOOKING_DATE, JOURNEY_DATE, EXPENSE_TRANSCATION_ID,
    TRAIN_NO, TRAIN_NAME, DEPARTURE_STN, DEPARTURE_TIME,
    ARRIVAL_STN, ARRIVAL_TIME, CHART_PREPARED
) VALUES (
    :pnr, :purpose, :bookingDate, :journeyDate, :expenseTxnId,
    :trainNo, :trainName, :departureStn, :departureTime,
    :arrivalStn, :arrivalTime, :chartPrepared
)
''', params);
      } else {
        // PNRDetails.PNR follows a PNR change via ON UPDATE CASCADE.
        await service.executeWriteQuery('''
UPDATE IRCTCPNRDetails
SET PNR = :pnr,
    PURPOSE = :purpose,
    BOOKING_DATE = :bookingDate,
    JOURNEY_DATE = :journeyDate,
    EXPENSE_TRANSCATION_ID = :expenseTxnId,
    TRAIN_NO = :trainNo,
    TRAIN_NAME = :trainName,
    DEPARTURE_STN = :departureStn,
    DEPARTURE_TIME = :departureTime,
    ARRIVAL_STN = :arrivalStn,
    ARRIVAL_TIME = :arrivalTime,
    CHART_PREPARED = :chartPrepared
WHERE PNR = :originalPnr
''', {...params, 'originalPnr': originalPnr});
        await service.executeWriteQuery(
          'DELETE FROM PNRDetails WHERE PNR = :pnr',
          {'pnr': pnr},
        );
      }

      for (final p in booking.passengers) {
        await service.executeWriteQuery('''
INSERT INTO PNRDetails
    (PNR, PASSENGER_NAME, STATUS, COACH, SEAT_NUMBER, BERTH_TYPE)
VALUES (:pnr, :name, :status, :coach, :seat, :berthType)
''', {
          'pnr': pnr,
          'name': p.name.trim(),
          'status': p.status.trim().toUpperCase(),
          'coach': text(p.coach)?.toUpperCase(),
          'seat': text(p.seatNumber),
          'berthType': text(p.berthType)?.toUpperCase(),
        });
      }
    });
    await JourneyReminderService.refresh();
  }

  /// Any one encrypted value from CardDetails, BankAccountDetails or
  /// DocumentMeta (null if all are empty). Used to check a passphrase matches the key in use.
  static Future<String?> getSampleEncryptedValue() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT VAL FROM (
    SELECT VAL FROM (SELECT CARD_NUMBER AS VAL FROM CardDetails LIMIT 1) c
    UNION ALL
    SELECT VAL FROM (SELECT ACCOUNT_NUMBER AS VAL FROM BankAccountDetails LIMIT 1) b
    UNION ALL
    SELECT VAL FROM (SELECT NAME AS VAL FROM DocumentMeta LIMIT 1) d
) samples
LIMIT 1
''');
    final rows = result['rows'] as List? ?? const [];
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first as Map)['VAL']?.toString();
  }

  /// Accounts.ID of every account that already has bank details saved.
  static Future<Set<String>> getAccountIdsWithBankDetails() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result =
        await service.executeReadQuery('SELECT ID FROM BankAccountDetails');
    return (result['rows'] as List? ?? const [])
        .map((row) => Map<String, dynamic>.from(row as Map)['ID'].toString())
        .toSet();
  }

  /// The saved bank details of an account (numbers still encrypted), or
  /// null if none.
  static Future<EncryptedBankDetails?> getBankAccountDetails(
      String accountId) async {
    final id = requirePositiveId(accountId, name: 'accountId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT ACCOUNT_NUMBER, IFSC, BRANCH, CUSTOMER_NUMBER
FROM BankAccountDetails
WHERE ID = :id
''', {'id': id});
    final rows = result['rows'] as List? ?? const [];
    if (rows.isEmpty) return null;
    final row = Map<String, dynamic>.from(rows.first as Map);
    return EncryptedBankDetails(
      accountNumber: row['ACCOUNT_NUMBER'].toString(),
      ifsc: row['IFSC']?.toString() ?? '',
      branch: row['BRANCH']?.toString(),
      customerNumber: row['CUSTOMER_NUMBER']?.toString(),
    );
  }

  /// Inserts or replaces a bank account's details; all values must already
  /// be encrypted.
  static Future<void> saveBankAccountDetails({
    required String accountId,
    required String encryptedAccountNumber,
    required String encryptedIfsc,
    required String? encryptedBranch,
    required String? encryptedCustomerNumber,
  }) async {
    final id = requirePositiveId(accountId, name: 'accountId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery('''
INSERT INTO BankAccountDetails (ID, ACCOUNT_NUMBER, IFSC, BRANCH, CUSTOMER_NUMBER)
VALUES (:id, :accountNumber, :ifsc, :branch, :customerNumber)
ON DUPLICATE KEY UPDATE
    ACCOUNT_NUMBER = VALUES(ACCOUNT_NUMBER),
    IFSC = VALUES(IFSC),
    BRANCH = VALUES(BRANCH),
    CUSTOMER_NUMBER = VALUES(CUSTOMER_NUMBER)
''', {
      'id': id,
      'accountNumber': encryptedAccountNumber,
      'ifsc': encryptedIfsc,
      'branch': encryptedBranch,
      'customerNumber': encryptedCustomerNumber,
    });
  }

  /// Accounts.ID of every account that already has card details saved.
  static Future<Set<String>> getAccountIdsWithCardDetails() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('SELECT ID FROM CardDetails');
    return (result['rows'] as List? ?? const [])
        .map((row) => Map<String, dynamic>.from(row as Map)['ID'].toString())
        .toSet();
  }

  /// Every saved card of the active accounts (values still encrypted):
  /// credit cards first, then debit cards, each by account name.
  static Future<List<WalletCard>> getWalletCards() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT a.ACCOUNT_NAME, a.ACCOUNT_TYPE,
       cd.CARD_NUMBER, cd.VALID_TO, cd.CVV, cd.PAYMENT_NETWORK
FROM CardDetails cd
JOIN Accounts a ON a.ID = cd.ID
WHERE a.IS_ACTIVE = 1
ORDER BY a.ACCOUNT_TYPE DESC, a.ACCOUNT_NAME
''');
    return [
      for (final r in result['rows'] as List? ?? const [])
        if (Map<String, dynamic>.from(r as Map) case final row)
          WalletCard(
            accountName: row['ACCOUNT_NAME']?.toString() ?? '',
            // ACCOUNT_TYPE 2 = credit card, 1 = bank account (debit card).
            isCredit: row['ACCOUNT_TYPE'].toString() == '2',
            details: EncryptedCardDetails(
              cardNumber: row['CARD_NUMBER'].toString(),
              validTo: row['VALID_TO'].toString(),
              cvv: row['CVV'].toString(),
              paymentNetwork: row['PAYMENT_NETWORK']?.toString() ?? '',
            ),
          ),
    ];
  }

  /// The encrypted card details saved for an account, or null if none.
  static Future<EncryptedCardDetails?> getCardDetails(String accountId) async {
    final id = requirePositiveId(accountId, name: 'accountId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT CARD_NUMBER, VALID_TO, CVV, PAYMENT_NETWORK
FROM CardDetails
WHERE ID = :id
''', {'id': id});
    final rows = result['rows'] as List? ?? const [];
    if (rows.isEmpty) return null;
    final row = Map<String, dynamic>.from(rows.first as Map);
    return EncryptedCardDetails(
      cardNumber: row['CARD_NUMBER'].toString(),
      validTo: row['VALID_TO'].toString(),
      cvv: row['CVV'].toString(),
      paymentNetwork: row['PAYMENT_NETWORK']?.toString() ?? '',
    );
  }

  /// Inserts or replaces the (already encrypted) card details of a card.
  static Future<void> saveCardDetails({
    required String accountId,
    required String encryptedCardNumber,
    required String encryptedValidTo,
    required String encryptedCvv,
    required String encryptedPaymentNetwork,
  }) async {
    final id = requirePositiveId(accountId, name: 'accountId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery('''
INSERT INTO CardDetails (ID, CARD_NUMBER, VALID_TO, CVV, PAYMENT_NETWORK)
VALUES (:id, :cardNumber, :validTo, :cvv, :network)
ON DUPLICATE KEY UPDATE
    CARD_NUMBER = VALUES(CARD_NUMBER),
    VALID_TO = VALUES(VALID_TO),
    CVV = VALUES(CVV),
    PAYMENT_NETWORK = VALUES(PAYMENT_NETWORK)
''', {
      'id': id,
      'cardNumber': encryptedCardNumber,
      'validTo': encryptedValidTo,
      'cvv': encryptedCvv,
      'network': encryptedPaymentNetwork,
    });
  }

  /// Every saved document, oldest first (names still encrypted).
  static Future<List<WalletDocument>> getWalletDocuments() async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery(
        'SELECT ID, NAME, TYPE, CARD_WIDTH, CARD_HEIGHT, CARD_COLOR '
        'FROM DocumentMeta '
        'ORDER BY ID');
    return [
      for (final r in result['rows'] as List? ?? const [])
        if (Map<String, dynamic>.from(r as Map) case final row)
          WalletDocument(
            id: int.parse(row['ID'].toString()),
            name: row['NAME'].toString(),
            type: int.parse(row['TYPE'].toString()),
            cardWidth: _nullableDouble(row['CARD_WIDTH']),
            cardHeight: _nullableDouble(row['CARD_HEIGHT']),
            cardColor: int.tryParse(row['CARD_COLOR']?.toString() ?? ''),
          ),
    ];
  }

  static double? _nullableDouble(Object? value) =>
      value == null ? null : double.tryParse(value.toString());

  /// The (still encrypted) name / value fields of one document.
  static Future<List<EncryptedDocumentField>> getDocumentDetails(
      int documentId) async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery(
      'SELECT NAME, `VALUE`, SIDE, NAME_X, NAME_Y, VALUE_X, VALUE_Y, '
      'NAME_SIZE, VALUE_SIZE '
      'FROM DocumentDetails WHERE ID = :id',
      {'id': documentId},
    );
    return [
      for (final r in result['rows'] as List? ?? const [])
        if (Map<String, dynamic>.from(r as Map) case final row)
          EncryptedDocumentField(
            name: row['NAME'].toString(),
            value: row['VALUE']?.toString() ?? '',
            side: row['SIDE']?.toString() == '${DocumentSide.back}'
                ? DocumentSide.back
                : DocumentSide.front,
            nameX: _nullableDouble(row['NAME_X']),
            nameY: _nullableDouble(row['NAME_Y']),
            valueX: _nullableDouble(row['VALUE_X']),
            valueY: _nullableDouble(row['VALUE_Y']),
            nameSize: _nullableDouble(row['NAME_SIZE']),
            valueSize: _nullableDouble(row['VALUE_SIZE']),
          ),
    ];
  }

  /// Saves a document and its fields together (names and values already
  /// encrypted; the card layout is stored as plain numbers). Nothing is
  /// saved if any insert fails.
  static Future<void> saveDocument({
    required String encryptedName,
    required int type,
    required List<EncryptedDocumentField> fields,
    double? cardWidth,
    double? cardHeight,
    int? cardColor,
  }) async {
    if (fields.isEmpty) {
      throw ArgumentError('A document needs at least one field.');
    }
    await MySqlService().runTransaction(MySqlConfig.fromDotEnv(), (tx) async {
      await tx.write(
        'INSERT INTO DocumentMeta '
        '(NAME, TYPE, CARD_WIDTH, CARD_HEIGHT, CARD_COLOR) '
        'VALUES (:name, :type, :cardWidth, :cardHeight, :cardColor)',
        {
          'name': encryptedName,
          'type': type,
          'cardWidth': cardWidth,
          'cardHeight': cardHeight,
          'cardColor': cardColor,
        },
      );
      // DocumentDetails has no auto-increment column, so LAST_INSERT_ID()
      // stays the new DocumentMeta.ID for every field.
      for (final field in fields) {
        await tx.write(
          'INSERT INTO DocumentDetails '
          '(ID, NAME, `VALUE`, SIDE, NAME_X, NAME_Y, VALUE_X, VALUE_Y, '
          'NAME_SIZE, VALUE_SIZE) '
          'VALUES (LAST_INSERT_ID(), :name, :value, :side, '
          ':nameX, :nameY, :valueX, :valueY, :nameSize, :valueSize)',
          {
            'name': field.name,
            'value': field.value,
            'side': field.side,
            'nameX': field.nameX,
            'nameY': field.nameY,
            'valueX': field.valueX,
            'valueY': field.valueY,
            'nameSize': field.nameSize,
            'valueSize': field.valueSize,
          },
        );
      }
    });
  }

  /// Deletes a booking; its passengers go with it (ON DELETE CASCADE).
  static Future<void> deleteIrctcBooking(String pnr) async {
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery(
      'DELETE FROM IRCTCPNRDetails WHERE PNR = :pnr',
      {'pnr': pnr},
    );
    await JourneyReminderService.refresh();
  }

  static Future<List<Map<String, dynamic>>> getAllMCCLocations() async {
    const sql = '''
SELECT
    l.ID as id,
    l.MCC_ID as mcc_id,
    l.NAME as name,
    l.GMAP_LINK as gmap_link,
    m.MCC_CODE as mcc_code,
    m.NAME as mcc_name
FROM MCCLocationDetails l
LEFT JOIN MCCCodeDetails m ON m.ID = l.MCC_ID
ORDER BY l.NAME ASC
''';

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final results = await service.executeReadQuery(sql);
    return (results['rows'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Map<String, dynamic> _mccLocationParams({
    required int mccId,
    required String name,
    String? gmapLink,
  }) {
    if (mccId <= 0) {
      throw ArgumentError('Invalid mccId: $mccId');
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('name cannot be empty');
    }
    final trimmedLink = gmapLink?.trim() ?? '';
    return {
      'mccId': mccId,
      'name': trimmedName,
      'gmapLink': trimmedLink.isEmpty ? null : trimmedLink,
    };
  }

  static Future<void> createMCCLocation({
    required int mccId,
    required String name,
    String? gmapLink,
  }) async {
    final params =
        _mccLocationParams(mccId: mccId, name: name, gmapLink: gmapLink);
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery('''
INSERT INTO MCCLocationDetails (MCC_ID, NAME, GMAP_LINK)
VALUES (:mccId, :name, :gmapLink)
''', params);
  }

  static Future<void> updateMCCLocation({
    required int id,
    required int mccId,
    required String name,
    String? gmapLink,
  }) async {
    if (id <= 0) {
      throw ArgumentError('Invalid id: $id');
    }
    final params = {
      ..._mccLocationParams(mccId: mccId, name: name, gmapLink: gmapLink),
      'id': id,
    };
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery('''
UPDATE MCCLocationDetails
SET MCC_ID = :mccId, NAME = :name, GMAP_LINK = :gmapLink
WHERE ID = :id
''', params);
  }

  static Future<void> deleteMCCLocation(int id) async {
    if (id <= 0) {
      throw ArgumentError('Invalid id: $id');
    }
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    await service.executeWriteQuery(
      'DELETE FROM MCCLocationDetails WHERE ID = :id',
      {'id': id},
    );
  }

  static const int _creditCardAccountType = 2;

  /// Replaces the CreditCardTransactions row (rewards + MCC) of a transaction
  /// when its from-account is a credit card; clears it otherwise.
  static Future<void> _syncCreditCardRewards({
    required MySqlService service,
    required int transactionId,
    required int fromAccountId,
    required double amount,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) async {
    await service.executeWriteQuery(
      'DELETE FROM CreditCardTransactions WHERE TRANSACTION_ID = :id',
      {'id': transactionId},
    );
    if (capId == null || capId.trim().isEmpty) return;

    final accountResult = await service.executeReadQuery(
      'SELECT ACCOUNT_TYPE FROM Accounts WHERE ID = :id',
      {'id': fromAccountId},
    );
    final rows = accountResult['rows'] as List? ?? const [];
    if (rows.isEmpty ||
        parseDouble(Map<String, dynamic>.from(rows.first as Map)['ACCOUNT_TYPE'])
                .round() !=
            _creditCardAccountType) {
      return;
    }

    await DirectExpenseService.createCreditCardTransaction(
      service: service,
      transactionId: transactionId,
      creditCardId: fromAccountId.toString(),
      capId: capId,
      amount: amount,
      mccCodeId: mccCodeId,
      mccLocationId: mccLocationId,
    );
  }

  static const String _insertAccountMovementSql = '''
INSERT INTO Transactions (
    AMOUNT,
    TRANSCATION_TYPE,
    CATEGORY_ID,
    SUB_CATEGORY_ID,
    FROM_ACCOUNT_ID,
    TO_ACCOUNT_ID,
    NOTES,
    DATE
)
VALUES (
    :amount,
    :transactionType,
    NULL,
    NULL,
    :fromAccountId,
    :toAccountId,
    :notes,
    :date
)
''';

  /// Inserts a transfer (type 3) or investment (type 4) from one account to
  /// another, syncs card rewards, then runs [afterInsert] in the same
  /// database transaction.
  static Future<void> _addAccountMovement({
    required int transactionType,
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    required String toAccountField,
    required String sameAccountMessage,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
    Future<void> Function(MySqlService service, int toAccountId)? afterInsert,
  }) async {
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final parsedFromAccountId = int.tryParse(fromAccountId);
    if (parsedFromAccountId == null) {
      throw ArgumentError('Invalid fromAccountId: $fromAccountId');
    }

    final parsedToAccountId = int.tryParse(toAccountId);
    if (parsedToAccountId == null) {
      throw ArgumentError('Invalid $toAccountField: $toAccountId');
    }

    if (parsedFromAccountId == parsedToAccountId) {
      throw ArgumentError(sameAccountMessage);
    }

    final params = <String, dynamic>{
      'amount': amount,
      'transactionType': transactionType,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedToAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.inTransaction(() async {
      await service.executeWriteQuery(_insertAccountMovementSql, params);
      final transactionId =
          await DirectExpenseService.readLastInsertId(service);
      await _syncCreditCardRewards(
        service: service,
        transactionId: transactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      );
      await afterInsert?.call(service, parsedToAccountId);
    });
  }

  static Future<void> addTransferTransaction({
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) =>
      _addAccountMovement(
        transactionType: 3,
        amount: amount,
        fromAccountId: fromAccountId,
        toAccountId: toAccountId,
        toAccountField: 'toAccountId',
        sameAccountMessage: 'From and To accounts must be different',
        notes: notes,
        date: date,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      );

  static Future<void> addInvestmentTransaction({
    required double amount,
    required String fromAccountId,
    required String investmentAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) =>
      _addAccountMovement(
        transactionType: 4,
        amount: amount,
        fromAccountId: fromAccountId,
        toAccountId: investmentAccountId,
        toAccountField: 'investmentAccountId',
        sameAccountMessage: 'From and investment accounts must be different',
        notes: notes,
        date: date,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
        afterInsert: (service, parsedInvestmentAccountId) =>
            service.executeWriteQuery(
          '''
INSERT INTO InvestmentAccountDetails (
    INVESTMENT_ACCOUNT_ID,
    CURRENT_VALUE,
    CREATED_DATE
)
VALUES (:investmentAccountId, :amount, :createdDate)
ON DUPLICATE KEY UPDATE
    CURRENT_VALUE = COALESCE(CURRENT_VALUE, 0) + VALUES(CURRENT_VALUE),
    CREATED_DATE = COALESCE(CREATED_DATE, VALUES(CREATED_DATE))
''',
          {
            'investmentAccountId': parsedInvestmentAccountId,
            'amount': amount,
            'createdDate': (date ?? DateTime.now()).millisecondsSinceEpoch,
          },
        ),
      );

  static Future<void> withdrawFromInvestment({
    required double amount,
    required String investmentAccountId,
    required String toBankAccountId,
    String? notes,
    DateTime? date,
  }) async {
    if (amount <= 0) {
      throw ArgumentError('Withdrawal amount must be greater than zero');
    }

    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }
    final parsedBankAccountId = int.tryParse(toBankAccountId);
    if (parsedBankAccountId == null) {
      throw ArgumentError('Invalid toBankAccountId: $toBankAccountId');
    }
    if (parsedInvestmentAccountId == parsedBankAccountId) {
      throw ArgumentError('Investment and bank accounts must be different');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final detailsResult = await service.executeReadQuery(
      'SELECT CURRENT_VALUE FROM InvestmentAccountDetails '
      'WHERE INVESTMENT_ACCOUNT_ID = :investmentAccountId',
      {'investmentAccountId': parsedInvestmentAccountId},
    );
    final rows = detailsResult['rows'] as List? ?? const [];
    final currentValue = rows.isEmpty
        ? 0.0
        : parseDouble(
            Map<String, dynamic>.from(rows.first as Map)['CURRENT_VALUE']);
    if (amount > currentValue) {
      throw ArgumentError('Withdrawal amount exceeds the current value');
    }

    await service.executeWriteQuery(
      _insertAccountMovementSql,
      {
        'amount': amount,
        'transactionType': 5,
        'fromAccountId': parsedInvestmentAccountId,
        'toAccountId': parsedBankAccountId,
        'notes': (notes ?? 'Investment withdrawal').trim(),
        'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
      },
    );
    await service.executeWriteQuery(
      '''
UPDATE InvestmentAccountDetails
SET CURRENT_VALUE = CURRENT_VALUE - :amount
WHERE INVESTMENT_ACCOUNT_ID = :investmentAccountId
''',
      {
        'amount': amount,
        'investmentAccountId': parsedInvestmentAccountId,
      },
    );
  }

  static Future<void> updateIncomeTransaction({
    required String transactionId,
    required double amount,
    required String accountId,
    required String categoryId,
    String? subCategoryId,
    required String notes,
    DateTime? date,
  }) async {
    final sql = '''
UPDATE Transactions
SET
    AMOUNT = :amount,
    TRANSCATION_TYPE = :transactionType,
    CATEGORY_ID = :categoryId,
    SUB_CATEGORY_ID = :subCategoryId,
    FROM_ACCOUNT_ID = NULL,
    TO_ACCOUNT_ID = :toAccountId,
    NOTES = :notes,
    DATE = :date
WHERE ID = :id
''';

    final parsedTransactionId = int.tryParse(transactionId);
    if (parsedTransactionId == null) {
      throw ArgumentError('Invalid transactionId: $transactionId');
    }

    final parsedAccountId = int.tryParse(accountId);
    if (parsedAccountId == null) {
      throw ArgumentError('Invalid accountId: $accountId');
    }

    final parsedCategoryId = int.tryParse(categoryId);
    if (parsedCategoryId == null) {
      throw ArgumentError('Invalid categoryId: $categoryId');
    }

    final parsedSubCategoryId =
        subCategoryId == null || subCategoryId.trim().isEmpty
            ? null
            : int.tryParse(subCategoryId);
    if (subCategoryId != null &&
        subCategoryId.trim().isNotEmpty &&
        parsedSubCategoryId == null) {
      throw ArgumentError('Invalid subCategoryId: $subCategoryId');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'id': parsedTransactionId,
      'amount': amount,
      'transactionType': 2,
      'categoryId': parsedCategoryId,
      'subCategoryId': parsedSubCategoryId,
      'toAccountId': parsedAccountId,
      'notes': notes.trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery(sql, params);
  }

  /// Updates a transfer (type 3) or investment (type 4) transaction and
  /// re-syncs its card rewards in one database transaction.
  static Future<void> _updateAccountMovement({
    required int transactionType,
    required String transactionId,
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    required String toAccountField,
    required String sameAccountMessage,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) async {
    const sql = '''
UPDATE Transactions
SET
    AMOUNT = :amount,
    TRANSCATION_TYPE = :transactionType,
    CATEGORY_ID = NULL,
    SUB_CATEGORY_ID = NULL,
    FROM_ACCOUNT_ID = :fromAccountId,
    TO_ACCOUNT_ID = :toAccountId,
    NOTES = :notes,
    DATE = :date
WHERE ID = :id
''';

    final parsedTransactionId = int.tryParse(transactionId);
    if (parsedTransactionId == null) {
      throw ArgumentError('Invalid transactionId: $transactionId');
    }

    final parsedFromAccountId = int.tryParse(fromAccountId);
    if (parsedFromAccountId == null) {
      throw ArgumentError('Invalid fromAccountId: $fromAccountId');
    }

    final parsedToAccountId = int.tryParse(toAccountId);
    if (parsedToAccountId == null) {
      throw ArgumentError('Invalid $toAccountField: $toAccountId');
    }

    if (parsedFromAccountId == parsedToAccountId) {
      throw ArgumentError(sameAccountMessage);
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'id': parsedTransactionId,
      'amount': amount,
      'transactionType': transactionType,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedToAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.inTransaction(() async {
      await service.executeWriteQuery(sql, params);
      await _syncCreditCardRewards(
        service: service,
        transactionId: parsedTransactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      );
    });
  }

  static Future<void> updateTransferTransaction({
    required String transactionId,
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) =>
      _updateAccountMovement(
        transactionType: 3,
        transactionId: transactionId,
        amount: amount,
        fromAccountId: fromAccountId,
        toAccountId: toAccountId,
        toAccountField: 'toAccountId',
        sameAccountMessage: 'From and To accounts must be different',
        notes: notes,
        date: date,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      );

  static Future<void> updateInvestmentTransaction({
    required String transactionId,
    required double amount,
    required String fromAccountId,
    required String investmentAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
    String? mccLocationId,
  }) =>
      _updateAccountMovement(
        transactionType: 4,
        transactionId: transactionId,
        amount: amount,
        fromAccountId: fromAccountId,
        toAccountId: investmentAccountId,
        toAccountField: 'investmentAccountId',
        sameAccountMessage: 'From and investment accounts must be different',
        notes: notes,
        date: date,
        capId: capId,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      );

  static Future<void> deleteTransaction(String transactionId) async {
    if (int.tryParse(transactionId) == null) {
      throw ArgumentError('Invalid transactionId: $transactionId');
    }
    await deleteTransactions([transactionId]);
  }

  static Future<void> deleteTransactions(List<String> transactionIds) async {
    final parsedIds = transactionIds
        .map((id) => int.tryParse(id))
        .where((id) => id != null)
        .cast<int>()
        .toSet()
        .toList();

    if (parsedIds.isEmpty) {
      return;
    }

    final inClause = parsedIds.join(',');
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    await service.executeWriteQuery(
      'DELETE FROM SplitwiseTransactions WHERE TRANSACTION_ID IN ($inClause)',
    );
    await service.executeWriteQuery(
      'DELETE FROM Transactions WHERE ID IN ($inClause)',
    );
  }

  static Future<TransactionModel?> getTransactionById(
      String transactionId) async {
    final parsedId = int.tryParse(transactionId);
    if (parsedId == null) {
      throw ArgumentError('Invalid transactionId: $transactionId');
    }

    final sql = "SELECT "
        "t.ID AS id, "
        "t.DATE AS date, "
        "t.NOTES AS description, "
        "t.AMOUNT AS amount, "
        "t.TRANSCATION_TYPE AS transaction_type, "
        "t.CATEGORY_ID AS category_id, "
        "t.SUB_CATEGORY_ID AS sub_category_id, "
        "t.FROM_ACCOUNT_ID AS from_account_id, "
        "t.TO_ACCOUNT_ID AS to_account_id, "
        "(SELECT COALESCE(SUM(cct.REWARDS), 0) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards, "
        "(SELECT COALESCE(cct.MCC_ID, NULL) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccCodeId, "
        "(SELECT cct.MCC_LOCATION_ID "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccLocationId, "
        "${linkedChargesSql('t')} AS charges, "
        "(SELECT cct.CAP_ID "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS credit_card_cap_id, "
        "c.CATEGORY_NAME AS category_name, "
        "s.SUB_CATEGORY_NAME AS sub_category_name, "
        "fa.ACCOUNT_NAME AS from_account_name, "
        "ta.ACCOUNT_NAME AS to_account_name "
        "FROM Transactions t "
        "LEFT JOIN Category c ON c.ID = t.CATEGORY_ID "
        "LEFT JOIN SubCategory s ON s.ID = t.SUB_CATEGORY_ID "
        "LEFT JOIN Accounts fa ON fa.ID = t.FROM_ACCOUNT_ID "
        "LEFT JOIN Accounts ta ON ta.ID = t.TO_ACCOUNT_ID "
        "WHERE t.ID = $parsedId "
        "LIMIT 1";

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final results = await service.executeReadQuery(sql);
    final rows = (results['rows'] as List? ?? []);
    if (rows.isEmpty) {
      return null;
    }

    final splitwiseSql = _splitwiseDetailsSql(
      'st.TRANSACTION_ID = $parsedId',
      orderBy: 'sf.NAME',
    );

    final splitwiseResults = await service.executeReadQuery(splitwiseSql);
    final splitwiseRows = (splitwiseResults['rows'] as List? ?? []);
    final splitwiseDetails = splitwiseRows
        .map((splitwiseRow) => _splitwiseDetailFromRow(
            Map<String, dynamic>.from(splitwiseRow as Map)))
        .toList();

    final splitwiseUserIds = _splitwiseUserIds(splitwiseDetails);

    final rowMap = Map<String, dynamic>.from(rows.first as Map);
    final type = _mapTransactionType(rowMap['transaction_type']);
    final isTransfer = type == 'transfer';
    final isInvestment = type == 'investment';
    final isIncome = type == 'income';

    return TransactionModel.fromJson({
      'id': rowMap['id'],
      'date': rowMap['date'],
      'description': rowMap['description'] ?? '',
      'amount': rowMap['amount'],
      'charges': rowMap['charges'],
      'rewards': rowMap['rewards'],
      'creditCardCapId': rowMap['credit_card_cap_id']?.toString(),
      'fromAccountId': rowMap['from_account_id']?.toString(),
      'toAccountId': rowMap['to_account_id']?.toString(),
      'type': type,
      'category': isTransfer
          ? 'Transfer'
          : (rowMap['category_name']?.toString() ??
              (isInvestment ? 'Investment' : null)),
      'subCategory':
          isTransfer ? rowMap['to_account_name'] : rowMap['sub_category_name'],
      'accountId':
          (isIncome ? rowMap['to_account_id'] : rowMap['from_account_id'])
              ?.toString(),
      'accountName':
          isIncome ? rowMap['to_account_name'] : rowMap['from_account_name'],
      'categoryId': rowMap['category_id']?.toString(),
      'subCategoryId': rowMap['sub_category_id']?.toString(),
      'investmentAccountId':
          isInvestment ? rowMap['to_account_id']?.toString() : null,
      'investmentAccountName': isInvestment ? rowMap['to_account_name'] : null,
      'splitwiseDetails': splitwiseDetails,
      'splitwiseUserIds': splitwiseUserIds,
      'includeSplitwise': splitwiseDetails.isNotEmpty,
      'mccCodeId': rowMap['mccCodeId']?.toString(),
      'mccLocationId': rowMap['mccLocationId']?.toString(),
    });
  }

  static Future<ActiveAccountsResult> getAllActiveAccounts() async {
    const sql = '''
SELECT
  a.ID,
  a.ACCOUNT_NAME,
  a.CURRENT_BALANCE,
  a.INITIAL_BALANCE,
  a.ACCOUNT_TYPE,
  a.IMG,
  ccd.TOTAL_LIMIT AS CREDIT_CARD_TOTAL_LIMIT,
  iad.TOTAL_INVESTED AS INVESTMENT_TOTAL_INVESTED,
  iad.TOTAL_WITHDRAW AS INVESTMENT_TOTAL_WITHDRAW,
  iad.CURRENT_INVESTED AS INVESTMENT_CURRENT_INVESTED,
  iad.CURRENT_VALUE AS INVESTMENT_CURRENT_VALUE,
  iad.XIRR AS INVESTMENT_XIRR
FROM Accounts a
LEFT JOIN CreditCardDetails ccd ON ccd.CREDIT_CARD_ID = a.ID
LEFT JOIN InvestmentAccountDetails iad ON iad.INVESTMENT_ACCOUNT_ID = a.ID
WHERE a.IS_ACTIVE = 1
''';
    MySqlConfig config = MySqlConfig.fromDotEnv();
    MySqlService service = MySqlService();
    await service.connect(config);
    final results = await service.executeReadQuery(sql);

    final bankAccounts = <BankAccount>[];
    final creditCardAccounts = <CreditCardAccount>[];
    final investmentAccounts = <InvestmentAccount>[];

    for (final row in results['rows'] as List) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final accountType = int.tryParse(rowMap['ACCOUNT_TYPE'].toString()) ?? 0;

      if (accountType == 1) {
        bankAccounts.add(
          BankAccount.fromJson({
            'id': rowMap['ID'],
            'name': rowMap['ACCOUNT_NAME'],
            'currentBalance': rowMap['CURRENT_BALANCE'],
            'initialBalance': rowMap['INITIAL_BALANCE'],
            'isActive': true,
            'logo': rowMap['IMG'],
          }),
        );
      } else if (accountType == 2) {
        creditCardAccounts.add(
          CreditCardAccount.fromJson({
            'id': rowMap['ID'],
            'name': rowMap['ACCOUNT_NAME'],
            'usedAmount': rowMap['CURRENT_BALANCE'],
            'totalLimit': rowMap['CREDIT_CARD_TOTAL_LIMIT'],
            'availableCredit': (parseDouble(rowMap['CREDIT_CARD_TOTAL_LIMIT']) -
                    parseDouble(rowMap['CURRENT_BALANCE']))
                .clamp(0, double.infinity)
                .toDouble(),
            'rewardPoints': 0,
            'isActive': true,
            'logo': rowMap['IMG'],
          }),
        );
      } else if (accountType == 3) {
        investmentAccounts.add(
          InvestmentAccount.fromJson({
            'id': rowMap['ID'],
            'name': rowMap['ACCOUNT_NAME'],
            'totalInvested': rowMap['INVESTMENT_TOTAL_INVESTED'] ??
                rowMap['CURRENT_BALANCE'],
            'currentValue': rowMap['INVESTMENT_CURRENT_VALUE'] ?? 0,
            'totalWithdraw': rowMap['INVESTMENT_TOTAL_WITHDRAW'] ?? 0,
            'currentInvested': rowMap['INVESTMENT_CURRENT_INVESTED'],
            'xirr': rowMap['INVESTMENT_XIRR'] ?? 0,
            'isActive': true,
          }),
        );
      }
    }

    return ActiveAccountsResult(
      bankAccounts: bankAccounts,
      creditCardAccounts: creditCardAccounts,
      investmentAccounts: investmentAccounts,
    );
  }

  static Future<void> updateInvestmentCurrentValue({
    required String investmentAccountId,
    required double currentValue,
  }) async {
    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }
    if (currentValue < 0) {
      throw ArgumentError('Current value cannot be negative');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    await service.executeWriteQuery(
      '''
INSERT INTO InvestmentAccountDetails (INVESTMENT_ACCOUNT_ID, CURRENT_VALUE)
VALUES (:investmentAccountId, :currentValue)
ON DUPLICATE KEY UPDATE CURRENT_VALUE = VALUES(CURRENT_VALUE)
''',
      {
        'investmentAccountId': parsedInvestmentAccountId,
        'currentValue': currentValue,
      },
    );
  }

  static Future<void> updateInvestmentXirr({
    required String investmentAccountId,
    required double xirr,
  }) async {
    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }
    if (!xirr.isFinite) {
      throw ArgumentError('XIRR must be a finite number');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    await service.executeWriteQuery(
      '''
UPDATE InvestmentAccountDetails
SET XIRR = :xirr
WHERE INVESTMENT_ACCOUNT_ID = :investmentAccountId
''',
      {
        'xirr': xirr,
        'investmentAccountId': parsedInvestmentAccountId,
      },
    );
  }

  /// Every transaction of any type where the investment account is the
  /// source or destination (deposits, withdrawals, income, expenses,
  /// transfers), newest first.
  static Future<List<InvestmentTransaction>> getInvestmentAccountTransactions(
    String investmentAccountId,
  ) async {
    final parsedId =
        requirePositiveId(investmentAccountId, name: 'investmentAccountId');
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery(
      '''
SELECT
    t.ID AS id,
    t.DATE AS date,
    t.AMOUNT AS amount,
    t.TRANSCATION_TYPE AS transaction_type,
    t.NOTES AS notes,
    (t.FROM_ACCOUNT_ID = :investmentAccountId) AS is_outflow,
    CASE WHEN t.FROM_ACCOUNT_ID = :investmentAccountId THEN ta.ACCOUNT_NAME
         ELSE fa.ACCOUNT_NAME END AS counterparty_name,
    c.CATEGORY_NAME AS category_name,
    s.SUB_CATEGORY_NAME AS sub_category_name
FROM Transactions t
LEFT JOIN Accounts fa ON fa.ID = t.FROM_ACCOUNT_ID
LEFT JOIN Accounts ta ON ta.ID = t.TO_ACCOUNT_ID
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
LEFT JOIN SubCategory s ON s.ID = t.SUB_CATEGORY_ID
WHERE t.FROM_ACCOUNT_ID = :investmentAccountId
   OR t.TO_ACCOUNT_ID = :investmentAccountId
ORDER BY t.DATE DESC, t.ID DESC
''',
      {'investmentAccountId': parsedId},
    );
    return (result['rows'] as List? ?? const []).map((row) {
      final map = Map<String, dynamic>.from(row as Map);
      final category = map['category_name']?.toString() ?? '';
      final subCategory = map['sub_category_name']?.toString() ?? '';
      return InvestmentTransaction(
        id: map['id'].toString(),
        date: DateTime.fromMillisecondsSinceEpoch(
          parseDouble(map['date']).round(),
        ),
        amount: parseDouble(map['amount']),
        transactionType: parseDouble(map['transaction_type']).round(),
        isOutflow: parseDouble(map['is_outflow']).round() == 1,
        counterpartyAccountName: map['counterparty_name']?.toString() ?? '',
        categoryName: subCategory.isEmpty || subCategory == category
            ? category
            : '$category / $subCategory',
        notes: map['notes']?.toString() ?? '',
      );
    }).toList();
  }

  static Future<double> calculateInvestmentXirr(
    String investmentAccountId,
  ) async {
    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    final detailsResult = await service.executeReadQuery(
      '''
SELECT CURRENT_VALUE
FROM InvestmentAccountDetails
WHERE INVESTMENT_ACCOUNT_ID = :investmentAccountId
''',
      {'investmentAccountId': parsedInvestmentAccountId},
    );
    final detailRows = detailsResult['rows'] as List? ?? const [];
    if (detailRows.isEmpty) {
      throw StateError('Investment account details were not found');
    }

    final details = Map<String, dynamic>.from(detailRows.first as Map);
    final currentValue = parseDouble(details['CURRENT_VALUE']);
    if (currentValue <= 0) {
      throw StateError(
        'A positive current value is required to calculate XIRR',
      );
    }

    final transactionsResult = await service.executeReadQuery(
      '''
SELECT AMOUNT, DATE, TRANSCATION_TYPE
FROM Transactions
WHERE (TRANSCATION_TYPE = 4 AND TO_ACCOUNT_ID = :investmentAccountId)
   OR (TRANSCATION_TYPE = 5 AND FROM_ACCOUNT_ID = :investmentAccountId)
ORDER BY DATE ASC
''',
      {'investmentAccountId': parsedInvestmentAccountId},
    );
    final transactionRows = transactionsResult['rows'] as List? ?? const [];
    final cashFlows = <({double amount, int date})>[];
    for (final row in transactionRows) {
      final transaction = Map<String, dynamic>.from(row as Map);
      final amount = parseDouble(transaction['AMOUNT']);
      final date = parseDouble(transaction['DATE']).round();
      final transactionType =
          parseDouble(transaction['TRANSCATION_TYPE']).round();
      if (amount == 0 || date <= 0) {
        continue;
      }
      cashFlows.add((
        amount: transactionType == 4 ? -amount : amount,
        date: date,
      ));
    }
    cashFlows.add((
      amount: currentValue,
      date: DateTime.now().millisecondsSinceEpoch,
    ));

    final xirr = _solveXirr(cashFlows);
    final annualizedReturn = xirr * 100;

    await service.executeWriteQuery(
      '''
UPDATE InvestmentAccountDetails
SET XIRR = :xirr
WHERE INVESTMENT_ACCOUNT_ID = :investmentAccountId
''',
      {
        'xirr': annualizedReturn,
        'investmentAccountId': parsedInvestmentAccountId,
      },
    );
    return annualizedReturn;
  }

  static double _solveXirr(List<({double amount, int date})> cashFlows) {
    if (!cashFlows.any((cashFlow) => cashFlow.amount < 0) ||
        !cashFlows.any((cashFlow) => cashFlow.amount > 0)) {
      throw StateError(
        'XIRR requires at least one investment and one positive cash flow',
      );
    }

    final firstDate = cashFlows
        .map((cashFlow) => cashFlow.date)
        .reduce((earliest, date) => date < earliest ? date : earliest);
    double xnpv(double rate) => cashFlows.fold<double>(
          0,
          (total, cashFlow) =>
              total +
              cashFlow.amount /
                  pow(
                    1 + rate,
                    (cashFlow.date - firstDate) /
                        Duration.millisecondsPerDay /
                        365,
                  ),
        );

    var lowerRate = -0.9999;
    var upperRate = 1.0;
    var lowerValue = xnpv(lowerRate);
    var upperValue = xnpv(upperRate);

    while (!_hasOppositeSigns(lowerValue, upperValue) && upperRate < 1000000) {
      upperRate = upperRate * 2 + 1;
      upperValue = xnpv(upperRate);
    }
    if (!_hasOppositeSigns(lowerValue, upperValue)) {
      throw StateError('Could not find a valid XIRR for these cash flows');
    }

    for (var iteration = 0; iteration < 100; iteration++) {
      final rate = (lowerRate + upperRate) / 2;
      final value = xnpv(rate);
      if (value.abs() < 0.000001) {
        return rate;
      }
      if (_hasOppositeSigns(lowerValue, value)) {
        upperRate = rate;
        upperValue = value;
      } else {
        lowerRate = rate;
        lowerValue = value;
      }
    }
    return (lowerRate + upperRate) / 2;
  }

  static bool _hasOppositeSigns(double first, double second) =>
      first == 0 || second == 0 || (first < 0) != (second < 0);

  static Future<({int billGenerationDate, DateTime createdDate})>
      getCreditCardStatementInfo(
    String creditCardId,
  ) async {
    final parsedCreditCardId = int.tryParse(creditCardId);
    if (parsedCreditCardId == null) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    try {
      final result = await service.executeReadQuery(
        'SELECT BILL_GENERATION_DATE, CREATED_DATE FROM CreditCardDetails '
        'WHERE CREDIT_CARD_ID = $parsedCreditCardId LIMIT 1',
      );
      final rows = result['rows'] as List? ?? const <dynamic>[];
      final details =
          rows.isEmpty ? null : Map<String, dynamic>.from(rows.first as Map);
      final billGenerationDate = int.tryParse(
        details?['BILL_GENERATION_DATE']?.toString() ?? '',
      );
      final createdDateValue = details?['CREATED_DATE']?.toString() ?? '';
      final createdDateEpoch = int.tryParse(createdDateValue);
      final createdDate = createdDateEpoch == null
          ? DateTime.tryParse(createdDateValue)
          : DateTime.fromMillisecondsSinceEpoch(createdDateEpoch);
      if (billGenerationDate == null ||
          billGenerationDate < 1 ||
          billGenerationDate > 31) {
        throw StateError(
            'No valid bill generation date configured for this card');
      }
      return (
        billGenerationDate: billGenerationDate,
        // Older cards may predate the CREATED_DATE column being populated.
        createdDate: createdDate ?? DateTime(2020),
      );
    } finally {
      await service.disconnect();
    }
  }

  static Future<List<TransactionModel>> getAllTransactionsAcrossAllTime({
    String? accountId,
    bool unauditedExpensesOnly = false,
  }) async {
    int? parsedAccountId;
    if (accountId != null && accountId.trim().isNotEmpty) {
      parsedAccountId = int.tryParse(accountId);
      if (parsedAccountId == null) {
        throw ArgumentError('Invalid accountId: $accountId');
      }
    }

    final accountFilter = parsedAccountId == null
        ? ''
        : ' AND (t.FROM_ACCOUNT_ID = $parsedAccountId OR t.TO_ACCOUNT_ID = $parsedAccountId)';
    const unauditedExpenseFilter = ' AND t.TRANSCATION_TYPE = 1 '
        'AND t.CATEGORY_ID IS NULL AND t.SUB_CATEGORY_ID IS NULL';
    final sql = "SELECT "
        "t.ID AS id, "
        "t.DATE AS date, "
        "t.NOTES AS description, "
        "t.AMOUNT AS amount, "
        "t.TRANSCATION_TYPE AS transaction_type, "
        "t.CATEGORY_ID AS category_id, "
        "t.SUB_CATEGORY_ID AS sub_category_id, "
        "t.FROM_ACCOUNT_ID AS from_account_id, "
        "t.TO_ACCOUNT_ID AS to_account_id, "
        "(SELECT COALESCE(SUM(cct.REWARDS), 0) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards, "
        "(SELECT COALESCE(SUM(CASE WHEN cccd.IS_BASE_REWARD_CAP = 1 THEN cct.REWARDS ELSE 0 END), 0) "
        "FROM CreditCardTransactions cct "
        "LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards_base, "
        "(SELECT COALESCE(SUM(CASE WHEN cccd.IS_BASE_REWARD_CAP = 0 THEN cct.REWARDS ELSE 0 END), 0) "
        "FROM CreditCardTransactions cct "
        "LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards_extra, "
        "(SELECT COALESCE(cct.MCC_ID, NULL) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccCodeId, "
        "(SELECT cct.MCC_LOCATION_ID "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccLocationId, "
        "${linkedChargesSql('t')} AS charges, "
        "c.CATEGORY_NAME AS category_name, "
        "s.SUB_CATEGORY_NAME AS sub_category_name, "
        "fa.ACCOUNT_NAME AS from_account_name, "
        "ta.ACCOUNT_NAME AS to_account_name "
        "FROM Transactions t "
        "LEFT JOIN Category c ON c.ID = t.CATEGORY_ID "
        "LEFT JOIN SubCategory s ON s.ID = t.SUB_CATEGORY_ID "
        "LEFT JOIN Accounts fa ON fa.ID = t.FROM_ACCOUNT_ID "
        "LEFT JOIN Accounts ta ON ta.ID = t.TO_ACCOUNT_ID "
        "WHERE 1 = 1"
        "$accountFilter "
        "${unauditedExpensesOnly ? unauditedExpenseFilter : ''} "
        "ORDER BY t.DATE DESC, t.ID DESC";

    debugPrint('getAllTransactionsAcrossAllTime SQL:\n$sql', wrapWidth: 1024);
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    final results = await service.executeReadQuery(sql);

    final rows = (results['rows'] as List? ?? []);
    final transactionIds = rows
        .map((row) => Map<String, dynamic>.from(row as Map)['id']?.toString())
        .where((id) => id != null && id.isNotEmpty)
        .cast<String>()
        .toList();

    final splitwiseByTransaction = <String, List<Map<String, dynamic>>>{};
    if (transactionIds.isNotEmpty) {
      final inClause = transactionIds.join(',');
      final splitwiseSql = _splitwiseDetailsSql(
        'st.TRANSACTION_ID IN ($inClause)',
        orderBy: 'st.TRANSACTION_ID, sf.NAME',
      );
      debugPrint(
          'getAllTransactionsAcrossAllTime splitwise SQL:\n$splitwiseSql',
          wrapWidth: 1024);
      final splitwiseResults = await service.executeReadQuery(splitwiseSql);
      final splitwiseRows = (splitwiseResults['rows'] as List? ?? []);
      for (final splitwiseRow in splitwiseRows) {
        final splitwiseMap = Map<String, dynamic>.from(splitwiseRow as Map);
        final transactionId = splitwiseMap['transaction_id']?.toString();
        if (transactionId == null || transactionId.isEmpty) {
          continue;
        }
        final splitwiseFriendId =
            splitwiseMap['splitwise_friend_id']?.toString();
        final friendName = splitwiseMap['friend_name']?.toString();
        final splitwiseEntry = {
          'splitwiseTransactionId':
              splitwiseMap['splitwise_transaction_id']?.toString(),
          'splitedAmount': parseDouble(splitwiseMap['splited_amount']),
          'isSettled': parseDouble(splitwiseMap['is_settled']) == 1,
          'friendId': splitwiseFriendId,
          'friendName': friendName,
          'dbFriendId': splitwiseMap['db_friend_id']?.toString(),
        };
        final existing =
            splitwiseByTransaction[transactionId] ?? <Map<String, dynamic>>[];
        existing.add(splitwiseEntry);
        splitwiseByTransaction[transactionId] = existing;
      }
    }

    final transactions = <TransactionModel>[];
    for (final row in rows) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final transactionId = rowMap['id']?.toString() ?? '';
      final description = rowMap['description']?.toString() ?? '';
      final categoryName = rowMap['category_name']?.toString() ?? '';
      final subCategoryName = rowMap['sub_category_name']?.toString() ?? '';
      final fromAccountName = rowMap['from_account_name']?.toString() ?? '';
      final toAccountName = rowMap['to_account_name']?.toString() ?? '';
      final amount = parseDouble(rowMap['amount']);
      final transactionType = _mapTransactionType(rowMap['transaction_type']);
      final categoryId = rowMap['category_id']?.toString() ?? '';
      final subCategoryId = rowMap['sub_category_id']?.toString() ?? '';
      final fromAccountId = rowMap['from_account_id']?.toString() ?? '';
      final toAccountId = rowMap['to_account_id']?.toString() ?? '';
      final rewards = parseDouble(rowMap['rewards']);
      final mccCodeId = rowMap['mccCodeId']?.toString();
      final mccLocationId = rowMap['mccLocationId']?.toString();
      var dateText = rowMap['date']?.toString() ?? '';
      var timeText = '';
      final epochMs = int.tryParse(dateText);
      if (unauditedExpensesOnly && epochMs != null) {
        final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
        String two(int v) => v.toString().padLeft(2, '0');
        dateText = '${dt.year}-${two(dt.month)}-${two(dt.day)}';
        timeText = '${two(dt.hour)}:${two(dt.minute)}';
      }
      String rewardsName = '';
      final accountIdValue = transactionType == 'transfer'
          ? fromAccountId
          : fromAccountId.isNotEmpty
              ? fromAccountId
              : toAccountId;

      double rewardsBase = 0;
      double rewardsExtra = rewards;

      if (transactionType == 'expense' && accountIdValue.isNotEmpty) {
        final parsedAccountId = int.tryParse(accountIdValue);
        if (parsedAccountId != null) {
          final split = await _rewardSplitForTransaction(
            transactionId: transactionId,
            accountId: parsedAccountId,
            amount: amount,
            rewards: rewards,
          );
          rewardsBase = split.base;
          rewardsExtra = split.extra;
          rewardsName = split.name;
        }
      }

      transactions.add(TransactionModel(
        id: transactionId,
        date: dateText,
        time: timeText,
        description: description,
        amount: amount,
        charges: parseDouble(rowMap['charges']),
        rewards: rewards,
        rewardsBase: rewardsBase,
        rewardsExtra: rewardsExtra,
        rewardsName: rewardsName,
        type: transactionType,
        category: categoryName,
        subCategory: subCategoryName,
        accountId: accountIdValue,
        accountName: transactionType == 'transfer'
            ? '$fromAccountName → $toAccountName'
            : fromAccountName,
        categoryId: categoryId,
        subCategoryId: subCategoryId,
        investmentAccountId: null,
        investmentAccountName: null,
        splitwiseDetails: splitwiseByTransaction[transactionId] ?? const [],
        splitwiseGroupId: null,
        splitwiseUserIds: const [],
        includeSplitwise: false,
        splitType: null,
        mccCodeId: mccCodeId,
        mccLocationId: mccLocationId,
      ));
    }

    return transactions;
  }

  /// Bank account balance as of the end of the given month: the current
  /// balance minus the net effect of every transaction dated after that month.
  static Future<Map<String, double>> getBankBalancesAtMonthEnd(
    String month,
    String year,
  ) async {
    final monthEnd = _getMonthRangeTimestamps(month, year).toTimestamp;
    final sql = "SELECT a.ID AS account_id, "
        "a.CURRENT_BALANCE - COALESCE(SUM(CASE WHEN t.TO_ACCOUNT_ID = a.ID "
        "THEN t.AMOUNT ELSE 0 END), 0) "
        "+ COALESCE(SUM(CASE WHEN t.FROM_ACCOUNT_ID = a.ID "
        "THEN t.AMOUNT ELSE 0 END), 0) AS balance "
        "FROM Accounts a "
        "LEFT JOIN Transactions t ON t.DATE > $monthEnd "
        "AND (t.FROM_ACCOUNT_ID = a.ID OR t.TO_ACCOUNT_ID = a.ID) "
        "WHERE a.ACCOUNT_TYPE = 1 "
        "GROUP BY a.ID, a.CURRENT_BALANCE";
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    final results = await service.executeReadQuery(sql);
    return {
      for (final row in (results['rows'] as List? ?? const []))
        Map<String, dynamic>.from(row as Map)['account_id'].toString():
            parseDouble(Map<String, dynamic>.from(row)['balance']),
    };
  }

  static Future<List<TransactionModel>> getAllTransactions(
    String month,
    String year, {
    String? accountId,
    DateTime? fromDate,
    DateTime? toDateExclusive,
  }) async {
    final monthRange = _getMonthRangeTimestamps(month, year);
    final fromTimestamp =
        fromDate?.millisecondsSinceEpoch ?? monthRange.fromTimestamp;
    final toTimestamp = toDateExclusive == null
        ? monthRange.toTimestamp
        : toDateExclusive.millisecondsSinceEpoch - 1;

    int? parsedAccountId;
    if (accountId != null && accountId.trim().isNotEmpty) {
      parsedAccountId = int.tryParse(accountId);
      if (parsedAccountId == null) {
        throw ArgumentError('Invalid accountId: $accountId');
      }
    }

    final accountFilter = parsedAccountId == null
        ? ''
        : ' AND (t.FROM_ACCOUNT_ID = $parsedAccountId OR t.TO_ACCOUNT_ID = $parsedAccountId)';

    final sql = "SELECT "
        "t.ID AS id, "
        "t.DATE AS date, "
        "t.NOTES AS description, "
        "t.AMOUNT AS amount, "
        "t.TRANSCATION_TYPE AS transaction_type, "
        "t.CATEGORY_ID AS category_id, "
        "t.SUB_CATEGORY_ID AS sub_category_id, "
        "t.FROM_ACCOUNT_ID AS from_account_id, "
        "t.TO_ACCOUNT_ID AS to_account_id, "
        "(SELECT COALESCE(SUM(cct.REWARDS), 0) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards, "
        "(SELECT COALESCE(SUM(CASE WHEN cccd.IS_BASE_REWARD_CAP = 1 THEN cct.REWARDS ELSE 0 END), 0) "
        "FROM CreditCardTransactions cct "
        "LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards_base, "
        "(SELECT COALESCE(SUM(CASE WHEN cccd.IS_BASE_REWARD_CAP = 0 THEN cct.REWARDS ELSE 0 END), 0) "
        "FROM CreditCardTransactions cct "
        "LEFT JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID "
        "WHERE cct.TRANSACTION_ID = t.ID) AS rewards_extra, "
        "(SELECT COALESCE(cct.MCC_ID, NULL) "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccCodeId, "
        "(SELECT cct.MCC_LOCATION_ID "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS mccLocationId, "
        "${linkedChargesSql('t')} AS charges, "
        "(SELECT cct.CAP_ID "
        "FROM CreditCardTransactions cct "
        "WHERE cct.TRANSACTION_ID = t.ID LIMIT 1) AS credit_card_cap_id, "
        "c.CATEGORY_NAME AS category_name, "
        "s.SUB_CATEGORY_NAME AS sub_category_name, "
        "fa.ACCOUNT_NAME AS from_account_name, "
        "ta.ACCOUNT_NAME AS to_account_name "
        "FROM Transactions t "
        "LEFT JOIN Category c ON c.ID = t.CATEGORY_ID "
        "LEFT JOIN SubCategory s ON s.ID = t.SUB_CATEGORY_ID "
        "LEFT JOIN Accounts fa ON fa.ID = t.FROM_ACCOUNT_ID "
        "LEFT JOIN Accounts ta ON ta.ID = t.TO_ACCOUNT_ID "
        "WHERE t.DATE >= $fromTimestamp AND t.DATE <= $toTimestamp"
        "$accountFilter "
        "ORDER BY t.DATE DESC, t.ID DESC";

    debugPrint('getAllTransactions SQL:\n$sql', wrapWidth: 1024);
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    final results = await service.executeReadQuery(sql);

    final rows = (results['rows'] as List? ?? []);
    final transactionIds = rows
        .map((row) => Map<String, dynamic>.from(row as Map)['id']?.toString())
        .where((id) => id != null && id.isNotEmpty)
        .cast<String>()
        .toList();

    final splitwiseByTransaction = <String, List<Map<String, dynamic>>>{};
    if (transactionIds.isNotEmpty) {
      final inClause = transactionIds.join(',');
      final splitwiseSql = _splitwiseDetailsSql(
        'st.TRANSACTION_ID IN ($inClause)',
        orderBy: 'st.TRANSACTION_ID, sf.NAME',
      );
      debugPrint('getAllTransactions splitwise SQL:\n$splitwiseSql',
          wrapWidth: 1024);
      final splitwiseResults = await service.executeReadQuery(splitwiseSql);
      final splitwiseRows = (splitwiseResults['rows'] as List? ?? []);
      for (final splitwiseRow in splitwiseRows) {
        final splitwiseMap = Map<String, dynamic>.from(splitwiseRow as Map);
        final transactionId = splitwiseMap['transaction_id']?.toString();
        if (transactionId == null || transactionId.isEmpty) {
          continue;
        }
        splitwiseByTransaction
            .putIfAbsent(transactionId, () => [])
            .add(_splitwiseDetailFromRow(splitwiseMap));
      }
    }

    final transactions = <TransactionModel>[];
    for (final row in rows) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final transactionId = rowMap['id']?.toString() ?? '';
      final type = _mapTransactionType(rowMap['transaction_type']);
      final isTransfer = type == 'transfer';
      final isInvestment = type == 'investment';
      final isIncome = type == 'income';
      final splitwiseDetails = splitwiseByTransaction[transactionId] ??
          const <Map<String, dynamic>>[];
      final splitwiseUserIds = _splitwiseUserIds(splitwiseDetails);

      final accountIdValue =
          (isIncome ? rowMap['to_account_id'] : rowMap['from_account_id'])
              ?.toString();
      final amount = parseDouble(rowMap['amount']);
      final rewards = parseDouble(rowMap['rewards']);
      String rewardsName = '';

      double rewardsBase = 0;
      double rewardsExtra = rewards;

      final hasCreditCardRewards = rowMap['credit_card_cap_id'] != null;
      if ((type == 'expense' ||
              ((isTransfer || isInvestment) && hasCreditCardRewards)) &&
          accountIdValue != null &&
          accountIdValue.isNotEmpty) {
        final parsedAccountId = int.tryParse(accountIdValue);
        if (parsedAccountId != null) {
          final split = await _rewardSplitForTransaction(
            transactionId: transactionId,
            accountId: parsedAccountId,
            amount: amount,
            rewards: rewards,
          );
          rewardsBase = split.base;
          rewardsExtra = split.extra;
          rewardsName = split.name;
        }
      }

      transactions.add(TransactionModel.fromJson({
        'id': rowMap['id'],
        'date': rowMap['date'],
        'description': rowMap['description'] ?? '',
        'amount': rowMap['amount'],
        'charges': rowMap['charges'],
        'rewards': rowMap['rewards'],
        'rewardsBase': rewardsBase,
        'rewardsExtra': rewardsExtra,
        'rewardsName': rewardsName,
        'creditCardCapId': rowMap['credit_card_cap_id']?.toString(),
        'mccCodeId': rowMap['mccCodeId']?.toString(),
        'mccLocationId': rowMap['mccLocationId']?.toString(),
        'fromAccountId': rowMap['from_account_id']?.toString(),
        'toAccountId': rowMap['to_account_id']?.toString(),
        'type': type,
        'category': isTransfer
            ? 'Transfer'
            : (rowMap['category_name']?.toString() ??
                (isInvestment ? 'Investment' : null)),
        'subCategory': isTransfer
            ? rowMap['to_account_name']
            : rowMap['sub_category_name'],
        'accountId': accountIdValue,
        'accountName':
            isIncome ? rowMap['to_account_name'] : rowMap['from_account_name'],
        'categoryId': rowMap['category_id']?.toString(),
        'subCategoryId': rowMap['sub_category_id']?.toString(),
        'investmentAccountId':
            isInvestment ? rowMap['to_account_id']?.toString() : null,
        'investmentAccountName':
            isInvestment ? rowMap['to_account_name'] : null,
        'splitwiseDetails': splitwiseDetails
            .map((detail) => {
                  ...detail,
                  'date': rowMap['date'],
                  'description': rowMap['description'] ?? '',
                  'totalAmount': parseDouble(rowMap['amount']),
                  'categoryId': rowMap['category_id']?.toString(),
                  'subCategoryId': rowMap['sub_category_id']?.toString(),
                })
            .toList(),
        'splitwiseUserIds': splitwiseUserIds,
        'includeSplitwise': splitwiseDetails.isNotEmpty,
      }));
    }

    return transactions;
  }

  static Future<Map<String, dynamic>> getMonthlyExpenses(
      String month, String year) async {
    final results = await Future.wait<dynamic>([
      getAllTransactions(month, year),
      getAllCategoriesAndSubCategories(type: 'expense'),
    ]);

    final transactions = results[0] as List<TransactionModel>;
    final categories = results[1] as List<Category>;
    final groupedExpenses = <String, Map<String, double>>{};

    void addAmount(String category, String subCategory, double amount) {
      final categoryName = category.isEmpty ? 'Uncategorized' : category;
      final subCategoryName =
          subCategory.isEmpty ? 'Uncategorized' : subCategory;
      final subCategories =
          groupedExpenses.putIfAbsent(categoryName, () => <String, double>{});
      subCategories[subCategoryName] =
          (subCategories[subCategoryName] ?? 0) + amount;
    }

    final expenseTransactions = transactions
        .where((transaction) => transaction.type == 'expense')
        .toList();
    for (final transaction in expenseTransactions) {
      addAmount(
        transaction.category ?? '',
        transaction.subCategory ?? '',
        transaction.amount,
      );

      for (final detail in transaction.splitwiseDetails ?? const []) {
        if (detail is Map && detail['isSettled'] != true) {
          addAmount(
            transaction.category ?? '',
            transaction.subCategory ?? '',
            -parseDouble(detail['splitedAmount']),
          );
        }
      }
    }

    final parsedYear = int.tryParse(year);
    if (parsedYear == null) {
      throw FormatException('Invalid year value: $year');
    }

    final monthlyExpenses = <Map<String, dynamic>>[];
    for (final categoryEntry in groupedExpenses.entries) {
      for (final subCategoryEntry in categoryEntry.value.entries) {
        if (subCategoryEntry.value == 0) {
          continue;
        }
        monthlyExpenses.add({
          'year': parsedYear,
          'month': month,
          'category': categoryEntry.key,
          'subCategory': subCategoryEntry.key,
          'expense': '₹${subCategoryEntry.value.toStringAsFixed(2)}',
        });
      }
    }

    final totalUnsettledSplitwiseExpense = expenseTransactions.fold<double>(
      0,
      (total, transaction) =>
          total +
          (transaction.splitwiseDetails ?? const [])
              .where((detail) => detail is Map && detail['isSettled'] != true)
              .fold<double>(
                0,
                (splitTotal, detail) =>
                    splitTotal + parseDouble(detail['splitedAmount']),
              ),
    );

    return {
      'monthlyExpenses': monthlyExpenses,
      'totalUnsettledSplitwiseExpense': totalUnsettledSplitwiseExpense,
      'rawTransactions': expenseTransactions.map((transaction) {
        final unsettledSplitwiseDetails =
            (transaction.splitwiseDetails ?? const [])
                .where((detail) => detail is Map && detail['isSettled'] != true)
                .map((detail) => Map<String, dynamic>.from(detail as Map))
                .toList();
        final unsettledSplitwiseAmount = unsettledSplitwiseDetails.fold<double>(
          0,
          (total, detail) => total + parseDouble(detail['splitedAmount']),
        );
        return {
          'id': transaction.id,
          'date': transaction.date,
          'description': transaction.description,
          'amount': transaction.amount,
          'type': 'Expense',
          'category': transaction.category ?? '',
          'subCategory': transaction.subCategory ?? '',
          'unsettledSplitwiseAmount': unsettledSplitwiseAmount,
          'unsettledSplitwiseDetails': unsettledSplitwiseDetails,
        };
      }).toList(),
      'categories': categories
          .map((category) => {
                'id': category.id,
                'name': category.name,
              })
          .toList(),
      'subCategories': categories
          .expand((category) => category.subCategories)
          .map((subCategory) => {
                'id': subCategory.id,
                'name': subCategory.name,
                'categoryId': subCategory.categoryId,
              })
          .toList(),
    };
  }

  /// Returns the month's actual cash movements.
  ///
  /// Splitwise expenses remain expenses when paid. A later Splitwise
  /// settlement is stored as type 5 with a negative amount, so it is counted
  /// as income in the month the repayment was received.
  static Future<({double income, double expense, double investment})>
      getMonthlyMoneyFlow(String month, String year) async {
    final range = _getMonthRangeTimestamps(month, year);
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final sql = 'SELECT '
        'COALESCE(SUM(CASE '
        'WHEN TRANSCATION_TYPE = 2 THEN AMOUNT '
        'WHEN TRANSCATION_TYPE = 5 THEN -AMOUNT '
        'ELSE 0 END), 0) AS total_income, '
        'COALESCE(SUM(CASE WHEN TRANSCATION_TYPE = 1 THEN AMOUNT ELSE 0 END), 0) AS total_expense, '
        'COALESCE(SUM(CASE WHEN TRANSCATION_TYPE = 4 THEN AMOUNT ELSE 0 END), 0) AS total_investment '
        'FROM Transactions '
        'WHERE DATE >= ${range.fromTimestamp} AND DATE <= ${range.toTimestamp}';
    final results = await service.executeReadQuery(sql);
    final rows = results['rows'] as List? ?? const [];
    final values = rows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(rows.first as Map);

    return (
      income: parseDouble(values['total_income']),
      expense: parseDouble(values['total_expense']),
      investment: parseDouble(values['total_investment']),
    );
  }

  static Future<
      ({
        List<Category> categories,
        double totalIncome,
        double totalExpense,
        double totalInvestment
      })> getExpenseCategories(String month, String year) async {
    final range = _getMonthRangeTimestamps(month, year);
    final fromTimestamp = range.fromTimestamp;
    final toTimestamp = range.toTimestamp;

    // Pre-calculate all splits once to avoid redundant subqueries
    final sql = "WITH splits AS ("
        "  SELECT TRANSACTION_ID, SUM(SPLITED_AMOUNT) AS total_split "
        "  FROM SplitwiseTransactions "
        "  WHERE COALESCE(IS_SETTLED, 0) = 0 "
        "  GROUP BY TRANSACTION_ID"
        "), "
        "expense_income_summary AS ("
        "  SELECT COALESCE(t.CATEGORY_ID, 0) AS category_id, SUM(t.AMOUNT - COALESCE(s.total_split, 0)) AS total_amount "
        "  FROM Transactions t "
        "  LEFT JOIN splits s ON s.TRANSACTION_ID = t.ID "
        "  WHERE t.TRANSCATION_TYPE IN (1, 2) "
        "  AND t.DATE >= $fromTimestamp AND t.DATE <= $toTimestamp "
        "  GROUP BY t.CATEGORY_ID"
        "), "
        "investment_summary AS ("
        "  SELECT t.FROM_ACCOUNT_ID, SUM(t.AMOUNT - COALESCE(s.total_split, 0)) AS total_amount "
        "  FROM Transactions t "
        "  LEFT JOIN splits s ON s.TRANSACTION_ID = t.ID "
        // Type 4 is investment (3 is a transfer), as in the other summaries.
        "  WHERE t.TRANSCATION_TYPE = 4 "
        "  AND t.DATE >= $fromTimestamp AND t.DATE <= $toTimestamp "
        "  GROUP BY t.FROM_ACCOUNT_ID"
        ") "
        "SELECT "
        "  c.ID AS category_id, "
        "  c.CATEGORY_NAME AS category_name, "
        "  c.BUDGET AS category_budget, "
        "  c.CATEGORY_TYPE AS category_type, "
        "  s.ID AS sub_category_id, "
        "  s.CATEGORY_ID AS sub_category_parent_id, "
        "  s.SUB_CATEGORY_NAME AS sub_category_name, "
        "  s.BUDGET AS sub_category_budget, "
        "  COALESCE(eis.total_amount, 0) AS category_total_amount "
        "FROM Category c "
        "LEFT JOIN SubCategory s ON s.CATEGORY_ID = c.ID "
        "LEFT JOIN expense_income_summary eis ON eis.CATEGORY_ID = c.ID "
        "WHERE c.CATEGORY_TYPE IN (1, 2) "
        "UNION ALL "
        "SELECT "
        "  'uncategorized_expense' AS category_id, "
        "  'Uncategorized' AS category_name, "
        "  0 AS category_budget, "
        "  1 AS category_type, "
        "  NULL AS sub_category_id, "
        "  NULL AS sub_category_parent_id, "
        "  NULL AS sub_category_name, "
        "  0 AS sub_category_budget, "
        "  COALESCE(eis.total_amount, 0) AS category_total_amount "
        "FROM expense_income_summary eis "
        "WHERE eis.category_id = 0 "
        "UNION ALL "
        "SELECT "
        "  CONCAT('inv_', a.ID) AS category_id, "
        "  a.ACCOUNT_NAME AS category_name, "
        "  0 AS category_budget, "
        "  3 AS category_type, "
        "  NULL AS sub_category_id, "
        "  NULL AS sub_category_parent_id, "
        "  NULL AS sub_category_name, "
        "  0 AS sub_category_budget, "
        "  COALESCE(inv.total_amount, 0) AS category_total_amount "
        "FROM Accounts a "
        "LEFT JOIN investment_summary inv ON inv.FROM_ACCOUNT_ID = a.ID "
        "WHERE EXISTS (SELECT 1 FROM investment_summary WHERE FROM_ACCOUNT_ID = a.ID) "
        "ORDER BY category_name ASC, sub_category_name ASC";

    debugPrint('getExpenseCategories optimized SQL:\n$sql', wrapWidth: 1024);
    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);
    final results = await service.executeReadQuery(sql);

    final rows = (results['rows'] as List? ?? []);
    final categoriesById = <String, Category>{};

    for (final row in rows) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final categoryId = rowMap['category_id']?.toString() ?? '';
      if (categoryId.isEmpty) {
        continue;
      }

      final existing = categoriesById[categoryId];
      final categoryName = rowMap['category_name']?.toString() ?? '';
      final categoryBudget = parseDouble(rowMap['category_budget']);
      final categoryTypeValue =
          int.tryParse(rowMap['category_type']?.toString() ?? '0') ?? 0;
      final categoryType = categoryTypeValue == 1
          ? 'expense'
          : categoryTypeValue == 2
              ? 'income'
              : 'investment';
      final categoryTotalAmount = parseDouble(rowMap['category_total_amount']);

      if (existing == null) {
        categoriesById[categoryId] = Category(
          id: categoryId,
          name: categoryName,
          budget: categoryBudget,
          type: categoryType,
          amount: categoryTotalAmount,
          subCategories: const [],
        );
      }

      final subCategoryId = rowMap['sub_category_id'];
      if (subCategoryId != null) {
        final currentCategory = categoriesById[categoryId]!;
        final updatedSubCategories =
            List<SubCategory>.from(currentCategory.subCategories)
              ..add(
                SubCategory(
                  id: subCategoryId.toString(),
                  categoryId: rowMap['sub_category_parent_id']?.toString() ??
                      categoryId,
                  name: rowMap['sub_category_name']?.toString() ?? '',
                  budget: parseDouble(rowMap['sub_category_budget']),
                ),
              );

        categoriesById[categoryId] = Category(
          id: currentCategory.id,
          name: currentCategory.name,
          budget: currentCategory.budget,
          type: currentCategory.type,
          amount: currentCategory.amount,
          subCategories: updatedSubCategories,
        );
      }
    }

    final categories = categoriesById.values.toList();

    double totalIncome = 0;
    double totalExpense = 0;
    double totalInvestment = 0;
    for (final cat in categories) {
      if (cat.type == 'expense')
        totalExpense += cat.amount;
      else if (cat.type == 'income')
        totalIncome += cat.amount;
      else if (cat.type == 'investment') totalInvestment += cat.amount;
    }

    return (
      categories: categories,
      totalIncome: totalIncome,
      totalExpense: totalExpense,
      totalInvestment: totalInvestment,
    );
  }

  /// Fetch all categories and subcategories from MySQL database
  /// Returns List of categories with nested subcategories populated
  static Future<List<Category>> getAllCategoriesAndSubCategories({
    String type = 'all', // 'all', 'expense', 'income', 'investment'
  }) async {
    String sql = '''
            SELECT 
                c.ID as category_id,
                c.CATEGORY_NAME as category_name,
                c.BUDGET as category_budget,
                c.CATEGORY_TYPE as category_type,
                s.ID as sub_category_id,
                s.SUB_CATEGORY_NAME as sub_category_name,
                s.BUDGET as sub_category_budget,
                s.CATEGORY_ID as sub_category_parent_id
            FROM Category c
            LEFT JOIN SubCategory s ON s.CATEGORY_ID = c.ID
            WHERE 1=1
        ''';

    // Filter by type if specified
    if (type != 'all') {
      int typeValue = 0;
      switch (type.toLowerCase()) {
        case 'expense':
          typeValue = 1;
          break;
        case 'income':
          typeValue = 2;
          break;
        case 'investment':
          typeValue = 3;
          break;
      }
      if (typeValue > 0) {
        sql += ' AND c.CATEGORY_TYPE = $typeValue';
      }
    }

    sql += ' ORDER BY c.CATEGORY_NAME, s.SUB_CATEGORY_NAME';

    try {
      MySqlConfig config = MySqlConfig.fromDotEnv();
      MySqlService service = MySqlService();
      await service.connect(config);

      final results = await service.executeReadQuery(sql);
      final rows = results['rows'] as List? ?? [];

      if (rows.isEmpty) {
        debugPrint('[DirectSqlService] No categories found in database');
        return <Category>[];
      }

      // Map to store categories by ID
      final Map<String, Category> categoriesById = {};

      for (final row in rows) {
        final rowMap = Map<String, dynamic>.from(row as Map);

        final categoryId = rowMap['category_id']?.toString() ?? '';
        final categoryName = rowMap['category_name']?.toString() ?? '';
        final categoryBudget = parseDouble(rowMap['category_budget']);
        final categoryTypeValue =
            int.tryParse(rowMap['category_type']?.toString() ?? '0') ?? 0;
        final categoryType = categoryTypeValue == 1
            ? 'expense'
            : categoryTypeValue == 2
                ? 'income'
                : 'investment';

        // Create or get category
        if (!categoriesById.containsKey(categoryId)) {
          categoriesById[categoryId] = Category(
            id: categoryId,
            name: categoryName,
            budget: categoryBudget,
            type: categoryType,
            amount: 0,
            subCategories: [],
          );
        }

        // Process subcategory if it exists
        final subCategoryId = rowMap['sub_category_id'];
        if (subCategoryId != null && subCategoryId.toString().isNotEmpty) {
          final subCategoryName = rowMap['sub_category_name']?.toString() ?? '';
          final subCategoryBudget = parseDouble(rowMap['sub_category_budget']);
          final subCategoryParentId =
              rowMap['sub_category_parent_id']?.toString() ?? categoryId;

          final subCategory = SubCategory(
            id: subCategoryId.toString(),
            categoryId: subCategoryParentId,
            name: subCategoryName,
            budget: subCategoryBudget,
          );

          // Add subcategory to its parent category
          final currentCategory = categoriesById[categoryId]!;
          final updatedSubCategories =
              List<SubCategory>.from(currentCategory.subCategories)
                ..add(subCategory);

          categoriesById[categoryId] = Category(
            id: currentCategory.id,
            name: currentCategory.name,
            budget: currentCategory.budget,
            type: currentCategory.type,
            amount: currentCategory.amount,
            subCategories: updatedSubCategories,
          );
        }
      }

      final categories = categoriesById.values.toList();

      debugPrint(
          '[DirectSqlService] Fetched ${categories.length} categories with nested subcategories');

      return categories;
    } catch (e) {
      debugPrint('[DirectSqlService] Error fetching categories: $e');
      return <Category>[];
    }
  }

  /// All-time points, using the same per-cap deduplication as the card overview.
  static Future<double> getCreditCardTotalRewardPoints(
    String creditCardId,
  ) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
      SELECT COALESCE(SUM(rewards.REWARDS), 0) AS total_rewards
      FROM (
        SELECT cct.CAP_ID, cct.TRANSACTION_ID, MAX(cct.REWARDS) AS REWARDS
        FROM CreditCardTransactions cct
        INNER JOIN CreditCardCapDetails cap ON cap.ID = cct.CAP_ID
        WHERE cap.CREDIT_CARD_ID = :creditCardId
        GROUP BY cct.CAP_ID, cct.TRANSACTION_ID
      ) rewards
    ''', {'creditCardId': id});
    final rows = result['rows'] as List;
    final row = Map<String, dynamic>.from(rows.single as Map);
    final points = double.tryParse(row['total_rewards'].toString());
    if (points == null || !points.isFinite) {
      throw StateError('Invalid total reward points returned by the database');
    }
    return points;
  }

  /// Card transactions with linked charges, stored rewards and the rewards
  /// recomputed from (amount + charges). Pass [transactionIds] to fetch only those.
  static Future<List<CardRewardTransaction>> getCreditCardRewardTransactions(
    String creditCardId, {
    List<String>? transactionIds,
  }) async {
    final id = requirePositiveId(creditCardId, name: 'creditCardId');
    var idFilter = '';
    if (transactionIds != null) {
      if (transactionIds.isEmpty) return const [];
      final parsed = transactionIds.map((value) {
        final txId = int.tryParse(value);
        if (txId == null || txId <= 0) {
          throw ArgumentError('Invalid transaction id: $value');
        }
        return txId;
      });
      idFilter = 'AND t.ID IN (${parsed.join(',')})';
    }
    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final result = await service.executeReadQuery('''
SELECT t.ID, t.AMOUNT, t.NOTES, t.DATE AS date_ms,
       DATE_FORMAT(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000),
         INTERVAL 330 MINUTE), '%Y-%m-%d') AS transaction_date,
       ${linkedChargesSql('t')} AS charges
FROM Transactions t
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
WHERE t.FROM_ACCOUNT_ID = :creditCardId
  AND t.TRANSCATION_TYPE <> 2
  AND ${notChargesNoteSql('t')}
  AND (c.CATEGORY_NAME IS NULL OR LOWER(TRIM(c.CATEGORY_NAME)) <> 'charges')
  $idFilter
ORDER BY t.DATE DESC, t.ID DESC
''', {'creditCardId': id});

    final capResult = await service.executeReadQuery('''
SELECT cct.TRANSACTION_ID, cct.CAP_ID, MAX(cct.REWARDS) AS REWARDS,
       MAX(cct.NOTES) AS REWARD_NOTES,
       MAX(cap.CAP_PERCENTAGE) AS CAP_PERCENTAGE,
       MAX(cap.REWARD_PER_AMOUNT) AS REWARD_PER_AMOUNT
FROM CreditCardTransactions cct
INNER JOIN CreditCardCapDetails cap ON cap.ID = cct.CAP_ID
INNER JOIN Transactions t ON t.ID = cct.TRANSACTION_ID
WHERE t.FROM_ACCOUNT_ID = :creditCardId
  $idFilter
GROUP BY cct.TRANSACTION_ID, cct.CAP_ID
''', {'creditCardId': id});
    final capsByTransaction = <String, List<Map<String, dynamic>>>{};
    for (final row in capResult['rows'] as List? ?? const <dynamic>[]) {
      final data = Map<String, dynamic>.from(row as Map);
      capsByTransaction
          .putIfAbsent(data['TRANSACTION_ID'].toString(), () => [])
          .add(data);
    }

    // Combined reward cap of each cap (null when not linked), loaded once.
    final combinedByCap = <int, CombinedRewardCapLimit?>{};
    for (final capId in {
      for (final caps in capsByTransaction.values)
        for (final cap in caps) parseInt(cap['CAP_ID']) ?? 0
    }) {
      combinedByCap[capId] =
          await DirectExpenseService.loadCombinedRewardCapLimit(service, capId);
    }

    return (result['rows'] as List? ?? const <dynamic>[]).map((row) {
      final data = Map<String, dynamic>.from(row as Map);
      final txId = data['ID'].toString();
      final txIdValue = parseInt(data['ID']) ?? 0;
      final dateMs = parseDouble(data['date_ms']).toInt();
      final amount = parseDouble(data['AMOUNT']);
      final charges = parseDouble(data['charges']);
      final caps = capsByTransaction[txId] ?? const [];
      var stored = 0.0;
      var calculated = 0.0;
      final storedNotes = <String>[];
      final calculatedNotes = <String>[];
      for (final cap in caps) {
        stored += parseDouble(cap['REWARDS']);
        final note = cap['REWARD_NOTES']?.toString() ?? '';
        if (note.isNotEmpty) storedNotes.add(note);
        final points = DirectExpenseService.calculateRewardPoints(
          amount: amount + charges,
          capPercentage: parseDouble(cap['CAP_PERCENTAGE']),
          rewardPerAmount: parseDouble(cap['REWARD_PER_AMOUNT']),
        );
        final combined = combinedByCap[parseInt(cap['CAP_ID']) ?? 0];
        if (combined == null) {
          calculated += points;
          continue;
        }
        final capped = combined.apply(
          calculated: points,
          transactionId: txIdValue,
          dateMs: dateMs,
        );
        calculated += capped.rewards;
        if (capped.note != null) calculatedNotes.add(capped.note!);
      }
      return CardRewardTransaction(
        id: txId,
        date: data['transaction_date']?.toString() ?? '',
        description: data['NOTES']?.toString() ?? '',
        amount: amount,
        charges: charges,
        rewards: stored,
        calculatedRewards: calculated,
        hasRewardRows: caps.isNotEmpty,
        rewardNotes: storedNotes.join('\n'),
        calculatedNotes: calculatedNotes.join('\n'),
      );
    }).toList();
  }

  /// Recomputes REWARDS for each cap row as
  /// [DirectExpenseService.calculateRewardPoints] of (amount + charges), then
  /// applies the cap's combined reward cap limit for the statement (0 once
  /// it is used up) and stores why in NOTES.
  /// Transactions run oldest first, so each one sees the combined usage of
  /// the transactions before it already recalculated.
  /// Transactions without a cap row are skipped because no cap can be inferred.
  static Future<({int updated, int skipped})> recalculateCreditCardRewards({
    required String creditCardId,
    required List<String> transactionIds,
  }) async {
    final cardId = requirePositiveId(creditCardId, name: 'creditCardId');
    final requested = transactionIds.map((id) {
      final parsed = int.tryParse(id);
      if (parsed == null || parsed <= 0) {
        throw ArgumentError('Invalid transaction id: $id');
      }
      return parsed;
    }).toSet();
    if (requested.isEmpty) return (updated: 0, skipped: 0);

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    final orderResult = await service.executeReadQuery('''
SELECT ID FROM Transactions
WHERE ID IN (${requested.join(',')})
ORDER BY DATE ASC, ID ASC
''');
    final ordered = [
      for (final row in orderResult['rows'] as List? ?? const <dynamic>[])
        parseInt(Map<String, dynamic>.from(row as Map)['ID'])!,
    ];
    // Ids with no Transactions row are counted as skipped below.
    final ids = [...ordered, ...requested.where((id) => !ordered.contains(id))];
    var updated = 0;
    var skipped = 0;
    await service.inTransaction(() async {
      for (final id in ids) {
        final txResult = await service.executeReadQuery('''
SELECT t.AMOUNT,
       ${linkedChargesSql('t')} AS charges
FROM Transactions t
WHERE t.ID = :id AND t.FROM_ACCOUNT_ID = :cardId
''', {'id': id, 'cardId': cardId});
        final txRows = txResult['rows'] as List? ?? const <dynamic>[];
        if (txRows.isEmpty) {
          skipped++;
          continue;
        }
        final tx = Map<String, dynamic>.from(txRows.first as Map);
        final total = parseDouble(tx['AMOUNT']) + parseDouble(tx['charges']);

        final capResult = await service.executeReadQuery('''
SELECT DISTINCT cct.CAP_ID, cap.CAP_PERCENTAGE, cap.REWARD_PER_AMOUNT
FROM CreditCardTransactions cct
INNER JOIN CreditCardCapDetails cap ON cap.ID = cct.CAP_ID
WHERE cct.TRANSACTION_ID = :id
''', {'id': id});
        final capRows = capResult['rows'] as List? ?? const <dynamic>[];
        if (capRows.isEmpty) {
          skipped++;
          continue;
        }
        for (final capRow in capRows) {
          final cap = Map<String, dynamic>.from(capRow as Map);
          final capId = parseDouble(cap['CAP_ID']).toInt();
          final capped = await DirectExpenseService.applyCombinedRewardCap(
            service: service,
            transactionId: id,
            capId: capId,
            calculated: DirectExpenseService.calculateRewardPoints(
              amount: total,
              capPercentage: parseDouble(cap['CAP_PERCENTAGE']),
              rewardPerAmount: parseDouble(cap['REWARD_PER_AMOUNT']),
            ),
          );
          await service.executeWriteQuery('''
UPDATE CreditCardTransactions SET REWARDS = :rewards, NOTES = :notes
WHERE TRANSACTION_ID = :id AND CAP_ID = :capId
''', {
            'rewards': capped.rewards,
            'notes': capped.note,
            'id': id,
            'capId': capId,
          });
        }
        updated++;
      }
    });
    return (updated: updated, skipped: skipped);
  }

  /// SELECT rows (CREDIT_CARD_ID, cycle_start, cycle_end) with each card's
  /// statement containing [date], from [StatementPeriod]. Cards without a
  /// valid bill generation day are left out.
  static Future<String> _billingCyclesSql(
    MySqlService service,
    DateTime date,
    String? creditCardId,
  ) async {
    var cardFilter = '';
    if (creditCardId != null && creditCardId.isNotEmpty) {
      cardFilter = ' AND CREDIT_CARD_ID = ${int.tryParse(creditCardId) ?? 0}';
    }
    final result = await service.executeReadQuery(
      'SELECT CREDIT_CARD_ID, BILL_GENERATION_DATE FROM CreditCardDetails '
      'WHERE BILL_GENERATION_DATE IS NOT NULL$cardFilter',
    );
    final cycles = <String>[];
    for (final row in result['rows'] as List? ?? const <dynamic>[]) {
      final map = Map<String, dynamic>.from(row as Map);
      final cardId = int.tryParse(map['CREDIT_CARD_ID']?.toString() ?? '');
      final billDay =
          int.tryParse(map['BILL_GENERATION_DATE']?.toString() ?? '');
      if (cardId == null || billDay == null || billDay < 1 || billDay > 31) {
        continue;
      }
      final statement = StatementPeriod.forDate(date, billDay);
      cycles.add('SELECT $cardId AS CREDIT_CARD_ID, '
          "DATE('${statement.sqlStartInclusive}') AS cycle_start, "
          "DATE('${statement.sqlEndExclusive}') AS cycle_end");
    }
    if (cycles.isEmpty) {
      return 'SELECT NULL AS CREDIT_CARD_ID, NULL AS cycle_start, '
          'NULL AS cycle_end FROM DUAL WHERE 1 = 0';
    }
    return cycles.join(' UNION ALL ');
  }

  /// Fetch all credit card caps from MySQL database
  /// Returns List of CreditCardCap objects
  static Future<List<CreditCardCap>> getAllCreditCardCaps({
    String? creditCardId,
    DateTime? referenceDate,
    bool throwOnError = false,
  }) async {
    final cycleDate = referenceDate ?? DateTime.now();
    // Filled in after connecting: one row per card with its statement
    // window from StatementPeriod (half-open: >= cycle_start, < cycle_end).
    const billingCyclesPlaceholder = '__BILLING_CYCLES__';
    String sql = '''
        WITH billing_cycles AS (
          $billingCyclesPlaceholder
        ),
        cap_transaction_rewards AS (
          SELECT
            CAP_ID,
            TRANSACTION_ID,
            MAX(REWARDS) AS REWARDS
          FROM CreditCardTransactions
          GROUP BY CAP_ID, TRANSACTION_ID
        ),
        card_spending AS (
          SELECT
            bc.CREDIT_CARD_ID,
            COALESCE(SUM(t.AMOUNT), 0) AS card_current_spend
          FROM billing_cycles bc
          LEFT JOIN Transactions t
            ON t.FROM_ACCOUNT_ID = bc.CREDIT_CARD_ID
            AND DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) >= bc.cycle_start
            AND DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) < bc.cycle_end
          GROUP BY bc.CREDIT_CARD_ID
        )
            SELECT 
                cccd.ID as id,
                cccd.CREDIT_CARD_ID as credit_card_id,
                cccd.CAP_NAME as cap_name,
                cccd.CAP_TOTAL_AMOUNT as cap_total_amount,
                cccd.CAP_PERCENTAGE as cap_percentage,
                    cccd.IS_BASE_REWARD_CAP as is_base_reward_cap,
                $_combinedCapColumns,
          COALESCE(SUM(CASE
            WHEN DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) >= bc.cycle_start
              AND DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) < bc.cycle_end
            THEN cct.REWARDS
            ELSE 0
          END), 0) as cap_current_amount,
          COALESCE(SUM(CASE
            WHEN DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) >= bc.cycle_start
              AND DATE(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000), INTERVAL 330 MINUTE)) < bc.cycle_end
            THEN t.AMOUNT
            ELSE 0
          END), 0) as cap_current_spend,
                cs.card_current_spend as card_current_spend,
                cccd.REWARD_PER_AMOUNT as reward_per_amount,
                COALESCE(SUM(cct.REWARDS), 0) as total_rewards
            FROM CreditCardCapDetails cccd
        INNER JOIN billing_cycles bc
          ON bc.CREDIT_CARD_ID = cccd.CREDIT_CARD_ID
        INNER JOIN card_spending cs
          ON cs.CREDIT_CARD_ID = cccd.CREDIT_CARD_ID
        $_combinedCapJoin
            LEFT JOIN cap_transaction_rewards cct ON cct.CAP_ID = cccd.ID
        LEFT JOIN Transactions t ON t.ID = cct.TRANSACTION_ID
            WHERE 1=1
        ''';

    // Filter by specific credit card if provided
    if (creditCardId != null && creditCardId.isNotEmpty) {
      sql += ' AND cccd.CREDIT_CARD_ID = ${int.tryParse(creditCardId) ?? 0}';
    }

    sql += ' GROUP BY cccd.ID, cccd.CREDIT_CARD_ID, cccd.CAP_NAME, '
        'cccd.CAP_TOTAL_AMOUNT, cccd.CAP_PERCENTAGE, '
        'cccd.IS_BASE_REWARD_CAP, '
        'ccr.ID, ccr.NAME, ccr.COMBINED_REWARD_CAP, '
        'cccd.REWARD_PER_AMOUNT, cs.card_current_spend '
        'ORDER BY cccd.CAP_NAME ASC';

    try {
      MySqlConfig config = MySqlConfig.fromDotEnv();
      MySqlService service = MySqlService();
      await service.connect(config);

      sql = sql.replaceFirst(
        billingCyclesPlaceholder,
        await _billingCyclesSql(service, cycleDate, creditCardId),
      );
      final results = await service.executeReadQuery(sql);
      final rows = results['rows'] as List? ?? [];

      if (rows.isEmpty) {
        debugPrint('[DirectSqlService] No credit card caps found in database');
        return <CreditCardCap>[];
      }

      final creditCardCaps = <CreditCardCap>[];
      final rowMaps = [
        for (final row in rows) Map<String, dynamic>.from(row as Map),
      ];

      // Statement points of all caps sharing each combined reward cap.
      final combinedUsed = <String, double>{};
      for (final rowMap in rowMaps) {
        final combinedId = rowMap['combined_id']?.toString();
        if (combinedId == null) continue;
        combinedUsed[combinedId] = (combinedUsed[combinedId] ?? 0) +
            parseDouble(rowMap['cap_current_amount']);
      }

      for (final rowMap in rowMaps) {
        final combinedId = rowMap['combined_id']?.toString();
        final combinedTotal = parseDouble(rowMap['combined_total']);
        final combinedCurrent =
            combinedId == null ? 0.0 : combinedUsed[combinedId] ?? 0;

        final id = rowMap['id']?.toString() ?? '';
        final creditCardIdValue = rowMap['credit_card_id']?.toString() ?? '';
        final capName = rowMap['cap_name']?.toString() ?? '';
        final capTotalAmount = parseDouble(rowMap['cap_total_amount']);
        final capPercentage = parseDouble(rowMap['cap_percentage']);
        final isBaseRewardCap = parseDouble(rowMap['is_base_reward_cap']) == 1;
        final capCurrentAmount = parseDouble(rowMap['cap_current_amount']);
        final capCurrentSpend = parseDouble(rowMap['cap_current_spend']);
        final cardCurrentSpend = parseDouble(rowMap['card_current_spend']);
        final totalRewards = parseDouble(rowMap['total_rewards']);

        // A linked cap can earn only what is left of both its own limit and
        // the combined limit for this statement.
        var remainingAmount = capTotalAmount - capCurrentAmount;
        if (combinedId != null) {
          final combinedRemaining = combinedTotal - combinedCurrent;
          if (combinedRemaining < remainingAmount) {
            remainingAmount = combinedRemaining;
          }
        }

        creditCardCaps.add(
          CreditCardCap(
            id: id,
            creditCardId: creditCardIdValue,
            capName: capName,
            capTotalAmount: capTotalAmount,
            capPercentage: capPercentage,
            capCurrentAmount: capCurrentAmount,
            capCurrentSpend: capCurrentSpend,
            cardCurrentSpend: cardCurrentSpend,
            remainingAmount: remainingAmount,
            totalRewards: totalRewards,
            rewardPerAmount:
                _rewardPerAmountOrDefault(rowMap['reward_per_amount']),
            isBaseRewardCap: isBaseRewardCap,
            combinedRewardCapId: combinedId,
            combinedRewardCapName: rowMap['combined_name']?.toString() ?? '',
            combinedRewardCapTotal: combinedTotal,
            combinedCurrentAmount: combinedCurrent,
          ),
        );
      }

      debugPrint(
          '[DirectSqlService] Fetched ${creditCardCaps.length} credit card caps');

      return creditCardCaps;
    } catch (e) {
      debugPrint('[DirectSqlService] Error fetching credit card caps: $e');
      if (throwOnError) rethrow;
      return <CreditCardCap>[];
    }
  }

  /// The card's reward caps (configuration only, usage fields zero) and every
  /// per-cap reward row of its transactions, so callers can total cap usage
  /// over any period (calendar month or billing statement).
  static Future<({List<CreditCardCap> caps, List<CapRewardEntry> entries})>
      getCreditCardCapRewardEntries(String creditCardId) async {
    final cardId = int.tryParse(creditCardId) ?? 0;
    final service = MySqlService();
    try {
      await service.connect(MySqlConfig.fromDotEnv());
      final capResult = await service.executeReadQuery('''
        SELECT cccd.ID, cccd.CREDIT_CARD_ID, cccd.CAP_NAME,
               cccd.CAP_TOTAL_AMOUNT, cccd.CAP_PERCENTAGE,
               cccd.REWARD_PER_AMOUNT, cccd.IS_BASE_REWARD_CAP,
               $_combinedCapColumns
        FROM CreditCardCapDetails cccd
        $_combinedCapJoin
        WHERE cccd.CREDIT_CARD_ID = $cardId
        ORDER BY cccd.CAP_NAME ASC
      ''');
      final entryResult = await service.executeReadQuery('''
        SELECT cct.CAP_ID AS cap_id,
               cct.TRANSACTION_ID AS transaction_id,
               MAX(cct.REWARDS) AS rewards,
               MAX(t.AMOUNT) AS amount,
               DATE_FORMAT(DATE_ADD(FROM_UNIXTIME(MAX(t.DATE) / 1000),
                 INTERVAL 330 MINUTE), '%Y-%m-%d') AS transaction_date
        FROM CreditCardTransactions cct
        INNER JOIN CreditCardCapDetails cccd ON cccd.ID = cct.CAP_ID
        INNER JOIN Transactions t ON t.ID = cct.TRANSACTION_ID
        WHERE cccd.CREDIT_CARD_ID = $cardId
        GROUP BY cct.CAP_ID, cct.TRANSACTION_ID
      ''');

      final caps = <CreditCardCap>[
        for (final row in (capResult['rows'] as List? ?? const []))
          () {
            final map = Map<String, dynamic>.from(row as Map);
            final total = parseDouble(map['CAP_TOTAL_AMOUNT']);
            return CreditCardCap(
              id: map['ID']?.toString() ?? '',
              creditCardId: map['CREDIT_CARD_ID']?.toString() ?? '',
              capName: map['CAP_NAME']?.toString() ?? '',
              capTotalAmount: total,
              capPercentage: parseDouble(map['CAP_PERCENTAGE']),
              remainingAmount: total,
              rewardPerAmount:
                  _rewardPerAmountOrDefault(map['REWARD_PER_AMOUNT']),
              isBaseRewardCap: parseDouble(map['IS_BASE_REWARD_CAP']) == 1,
              combinedRewardCapId: map['combined_id']?.toString(),
              combinedRewardCapName: map['combined_name']?.toString() ?? '',
              combinedRewardCapTotal: parseDouble(map['combined_total']),
            );
          }(),
      ];
      final entries = <CapRewardEntry>[
        for (final row in (entryResult['rows'] as List? ?? const []))
          () {
            final map = Map<String, dynamic>.from(row as Map);
            return CapRewardEntry(
              capId: map['cap_id']?.toString() ?? '',
              transactionId: map['transaction_id']?.toString() ?? '',
              date: map['transaction_date']?.toString() ?? '',
              amount: parseDouble(map['amount']),
              rewards: parseDouble(map['rewards']),
            );
          }(),
      ];
      return (caps: caps, entries: entries);
    } finally {
      await service.disconnect();
    }
  }
}

import 'dart:math' show pow;

import 'package:flutter/foundation.dart' hide Category;
import 'package:finance_app/models/models.dart';
import 'package:finance_app/services/direct_expense_service.dart';
import 'package:finance_app/services/mysql_service.dart';
import 'package:finance_app/utils/statement_period.dart';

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
  });

  final String id;
  final String date;
  final String description;
  final double amount;
  final double charges;
  final double rewards;
  final double calculatedRewards;
  final bool hasRewardRows;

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

class CreditCardDetailData {
  const CreditCardDetailData({
    required this.caps,
    required this.redemptionMethods,
    required this.totalCharges,
    required this.totalIncome,
    this.hasStatementCaps = true,
  });

  final List<CreditCardCap> caps;
  final List<RewardRedemptionMethod> redemptionMethods;
  final double totalCharges;
  final double totalIncome;
  final bool hasStatementCaps;
}

class DirectSqlService {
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
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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
      charges: _toDouble(row['total_charges']),
      income: _toDouble(row['total_income']),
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
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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
        amount: _toDouble(data['AMOUNT']),
        type: _toDouble(data['TRANSCATION_TYPE']) == 1 ? 'expense' : 'income',
        category: data['CATEGORY_NAME'] as String?,
        fromAccountId: data['FROM_ACCOUNT_ID']?.toString(),
        toAccountId: data['TO_ACCOUNT_ID']?.toString(),
      );
    }).toList();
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
      final used = _toDouble(data['CURRENT_BALANCE']).abs();
      final limit = _toDouble(data['TOTAL_LIMIT']);
      return CreditCardAccount(
        id: data['ID'].toString(),
        name: data['ACCOUNT_NAME'] as String,
        usedAmount: used,
        totalLimit: limit,
        availableCredit: (limit - used).clamp(0, double.infinity).toDouble(),
        rewardPoints: _toDouble(data['CURRENT_REWARD_POINTS']),
        isActive: _toDouble(data['IS_ACTIVE']) == 1,
        logo: data['IMG'] as String?,
      );
    }).toList();
  }

  static Future<CreditCardDetailData> getCreditCardDetails(
    String creditCardId,
  ) async {
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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
SELECT ID, CREDIT_CARD_ID, CAP_NAME, CAP_TOTAL_AMOUNT, CAP_PERCENTAGE,
       REWARD_PER_AMOUNT, IS_BASE_REWARD_CAP
FROM CreditCardCapDetails
WHERE CREDIT_CARD_ID = :creditCardId
ORDER BY CAP_NAME, ID
''', params);
    final caps = (capResult['rows'] as List).map((row) {
      final cap = Map<String, dynamic>.from(row as Map);
      return CreditCardCap(
        id: cap['ID'].toString(),
        creditCardId: cap['CREDIT_CARD_ID'].toString(),
        capName: cap['CAP_NAME'] as String,
        capTotalAmount: _toDouble(cap['CAP_TOTAL_AMOUNT']),
        capPercentage: _toDouble(cap['CAP_PERCENTAGE']),
        rewardPerAmount: _toDouble(cap['REWARD_PER_AMOUNT']),
        isBaseRewardCap: _toDouble(cap['IS_BASE_REWARD_CAP']) == 1,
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
    final statementCaps = await getAllCreditCardCaps(
      creditCardId: creditCardId,
      throwOnError: true,
    );
    final statementCapsById = {for (final cap in statementCaps) cap.id: cap};
    return CreditCardDetailData(
      caps: caps.map((cap) => statementCapsById[cap.id] ?? cap).toList(),
      hasStatementCaps: statementCaps.isNotEmpty,
      redemptionMethods: methods,
      totalCharges: _toDouble(totals['total_charges']),
      totalIncome: _toDouble(totals['total_income']),
    );
  }

  static Future<void> createRewardRedemption({
    required String creditCardId,
    required String redemptionName,
    required int valuePerPoint,
    required int charges,
    required int maxRedemptionPercentage,
  }) async {
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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

  static double _toDouble(dynamic value) {
    if (value == null) {
      return 0;
    }
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value) ?? 0;
    }
    return 0;
  }

  static ({double baseRewards, double extraRewards}) calculateRewardBreakdown({
    required double amount,
    required double totalRewards,
    required List<Map<String, dynamic>> baseCaps,
  }) {
    double baseRewards = 0;
    for (final cap in baseCaps) {
      final capPercentage =
          _toDouble(cap['CAP_PERCENTAGE'] ?? cap['capPercentage']);
      final rewardPerAmount =
          _toDouble(cap['REWARD_PER_AMOUNT'] ?? cap['rewardPerAmount']);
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

  static Future<double> _linkedChargesForTransaction(
    MySqlService service,
    String transactionId,
  ) async {
    final id = int.tryParse(transactionId);
    if (id == null) return 0;
    final result = await service.executeReadQuery(
      "SELECT COALESCE(SUM(AMOUNT), 0) AS total FROM Transactions "
      "WHERE NOTES = 'Charges for $id'",
    );
    final rows = result['rows'] as List? ?? const <dynamic>[];
    if (rows.isEmpty) return 0;
    return _toDouble(Map<String, dynamic>.from(rows.first as Map)['total']);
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

    final baseCapPercentage = _toDouble(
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

    final currentCapPercentage = _toDouble(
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
            _toDouble(values['total_amount']);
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
              amount: _toDouble(row['total_amount']),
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

  static Future<void> createAccount({
    required String accountName,
    required String accountType,
    required double initialBalance,
    double? totalLimit,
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

  static Future<void> createCreditCardCap({
    required String creditCardId,
    required String capName,
    required double capTotalAmount,
    required double capPercentage,
    double rewardPerAmount = 100,
  }) async {
    final parsedCreditCardId = int.tryParse(creditCardId);
    if (parsedCreditCardId == null || parsedCreditCardId <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
    final trimmedName = capName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('capName cannot be empty');
    }

    const sql = '''
INSERT INTO CreditCardCapDetails (
    CREDIT_CARD_ID,
    CAP_NAME,
    CAP_TOTAL_AMOUNT,
    CAP_PERCENTAGE,
    REWARD_PER_AMOUNT,
    IS_BASE_REWARD_CAP
)
VALUES (
    :creditCardId,
    :capName,
    :capTotalAmount,
    :capPercentage,
    :rewardPerAmount,
    0
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    await service.executeWriteQuery(sql, {
      'creditCardId': parsedCreditCardId,
      'capName': trimmedName,
      'capTotalAmount': capTotalAmount,
      'capPercentage': capPercentage,
      'rewardPerAmount': rewardPerAmount,
    });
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
        _toDouble(Map<String, dynamic>.from(rows.first as Map)['ACCOUNT_TYPE'])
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
    );
  }

  static Future<void> addTransferTransaction({
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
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
    NULL,
    NULL,
    :fromAccountId,
    :toAccountId,
    :notes,
    :date
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final parsedFromAccountId = int.tryParse(fromAccountId);
    if (parsedFromAccountId == null) {
      throw ArgumentError('Invalid fromAccountId: $fromAccountId');
    }

    final parsedToAccountId = int.tryParse(toAccountId);
    if (parsedToAccountId == null) {
      throw ArgumentError('Invalid toAccountId: $toAccountId');
    }

    if (parsedFromAccountId == parsedToAccountId) {
      throw ArgumentError('From and To accounts must be different');
    }

    final params = <String, dynamic>{
      'amount': amount,
      'transactionType': 3,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedToAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery('START TRANSACTION');
    try {
      await service.executeWriteQuery(sql, params);
      final transactionId =
          await DirectExpenseService.readLastInsertId(service);
      await _syncCreditCardRewards(
        service: service,
        transactionId: transactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
      );
      await service.executeWriteQuery('COMMIT');
    } catch (_) {
      await service.executeWriteQuery('ROLLBACK');
      rethrow;
    }
  }

  static Future<void> addInvestmentTransaction({
    required double amount,
    required String fromAccountId,
    required String investmentAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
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
    NULL,
    NULL,
    :fromAccountId,
    :toAccountId,
    :notes,
    :date
)
''';

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final parsedFromAccountId = int.tryParse(fromAccountId);
    if (parsedFromAccountId == null) {
      throw ArgumentError('Invalid fromAccountId: $fromAccountId');
    }

    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }

    if (parsedFromAccountId == parsedInvestmentAccountId) {
      throw ArgumentError('From and investment accounts must be different');
    }

    final params = <String, dynamic>{
      'amount': amount,
      'transactionType': 4,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedInvestmentAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery('START TRANSACTION');
    try {
      await service.executeWriteQuery(sql, params);
      final transactionId =
          await DirectExpenseService.readLastInsertId(service);
      await _syncCreditCardRewards(
        service: service,
        transactionId: transactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
      );
      await service.executeWriteQuery(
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
      );
      await service.executeWriteQuery('COMMIT');
    } catch (_) {
      await service.executeWriteQuery('ROLLBACK');
      rethrow;
    }
  }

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
        : _toDouble(
            Map<String, dynamic>.from(rows.first as Map)['CURRENT_VALUE']);
    if (amount > currentValue) {
      throw ArgumentError('Withdrawal amount exceeds the current value');
    }

    await service.executeWriteQuery(
      '''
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
''',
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

  static Future<void> updateTransferTransaction({
    required String transactionId,
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
  }) async {
    final sql = '''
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
      throw ArgumentError('Invalid toAccountId: $toAccountId');
    }

    if (parsedFromAccountId == parsedToAccountId) {
      throw ArgumentError('From and To accounts must be different');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'id': parsedTransactionId,
      'amount': amount,
      'transactionType': 3,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedToAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery('START TRANSACTION');
    try {
      await service.executeWriteQuery(sql, params);
      await _syncCreditCardRewards(
        service: service,
        transactionId: parsedTransactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
      );
      await service.executeWriteQuery('COMMIT');
    } catch (_) {
      await service.executeWriteQuery('ROLLBACK');
      rethrow;
    }
  }

  static Future<void> updateInvestmentTransaction({
    required String transactionId,
    required double amount,
    required String fromAccountId,
    required String investmentAccountId,
    String? notes,
    DateTime? date,
    String? capId,
    String? mccCodeId,
  }) async {
    final sql = '''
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

    final parsedInvestmentAccountId = int.tryParse(investmentAccountId);
    if (parsedInvestmentAccountId == null) {
      throw ArgumentError('Invalid investmentAccountId: $investmentAccountId');
    }

    if (parsedFromAccountId == parsedInvestmentAccountId) {
      throw ArgumentError('From and investment accounts must be different');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    final params = <String, dynamic>{
      'id': parsedTransactionId,
      'amount': amount,
      'transactionType': 4,
      'fromAccountId': parsedFromAccountId,
      'toAccountId': parsedInvestmentAccountId,
      'notes': (notes ?? '').trim(),
      'date': (date ?? DateTime.now()).millisecondsSinceEpoch,
    };

    await service.executeWriteQuery('START TRANSACTION');
    try {
      await service.executeWriteQuery(sql, params);
      await _syncCreditCardRewards(
        service: service,
        transactionId: parsedTransactionId,
        fromAccountId: parsedFromAccountId,
        amount: amount,
        capId: capId,
        mccCodeId: mccCodeId,
      );
      await service.executeWriteQuery('COMMIT');
    } catch (_) {
      await service.executeWriteQuery('ROLLBACK');
      rethrow;
    }
  }

  static Future<void> deleteTransaction(String transactionId) async {
    final parsedId = int.tryParse(transactionId);
    if (parsedId == null) {
      throw ArgumentError('Invalid transactionId: $transactionId');
    }

    final config = MySqlConfig.fromDotEnv();
    final service = MySqlService();
    await service.connect(config);

    await service.executeWriteQuery(
      'DELETE FROM SplitwiseTransactions WHERE TRANSACTION_ID = :id',
      {'id': parsedId},
    );
    await service.executeWriteQuery(
      'DELETE FROM Transactions WHERE ID = :id',
      {'id': parsedId},
    );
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

    final splitwiseSql = "SELECT "
        "st.TRANSACTION_ID AS transaction_id, "
        "st.SPLITWISE_TRANSACTION_ID AS splitwise_transaction_id, "
        "st.SPLITED_AMOUNT AS splited_amount, "
        "COALESCE(st.IS_SETTLED, 0) AS is_settled, "
        "sf.ID AS db_friend_id, "
        "sf.SPLITWISE_FRIEND_ID AS splitwise_friend_id, "
        "sf.NAME AS friend_name "
        "FROM SplitwiseTransactions st "
        "JOIN SplitwiseFriends sf ON sf.ID = st.FRIEND_ID "
        "WHERE st.TRANSACTION_ID = $parsedId "
        "ORDER BY sf.NAME";

    final splitwiseResults = await service.executeReadQuery(splitwiseSql);
    final splitwiseRows = (splitwiseResults['rows'] as List? ?? []);
    final splitwiseDetails = splitwiseRows.map((splitwiseRow) {
      final splitwiseMap = Map<String, dynamic>.from(splitwiseRow as Map);
      final splitwiseFriendId = splitwiseMap['splitwise_friend_id']?.toString();
      final dbFriendId = splitwiseMap['db_friend_id']?.toString();
      return {
        'splitwiseTransactionId':
            splitwiseMap['splitwise_transaction_id']?.toString() ?? '',
        'friendId': splitwiseFriendId ?? dbFriendId ?? '',
        'userId': splitwiseFriendId ?? dbFriendId ?? '',
        'splitwiseUserId': splitwiseFriendId ?? dbFriendId ?? '',
        'friendName': splitwiseMap['friend_name']?.toString() ?? '',
        'splitedAmount': _toDouble(splitwiseMap['splited_amount']),
        'isSettled': _toDouble(splitwiseMap['is_settled']) == 1,
      };
    }).toList();

    final splitwiseUserIds = splitwiseDetails
        .map((detail) =>
            (detail['splitwiseUserId'] ?? detail['friendId'])?.toString())
        .where((id) => id != null && id.isNotEmpty)
        .cast<String>()
        .toList();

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
            'availableCredit': (_toDouble(rowMap['CREDIT_CARD_TOTAL_LIMIT']) -
                    _toDouble(rowMap['CURRENT_BALANCE']))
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
    final currentValue = _toDouble(details['CURRENT_VALUE']);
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
      final amount = _toDouble(transaction['AMOUNT']);
      final date = _toDouble(transaction['DATE']).round();
      final transactionType =
          _toDouble(transaction['TRANSCATION_TYPE']).round();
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
      final splitwiseSql = "SELECT "
          "st.TRANSACTION_ID AS transaction_id, "
          "st.SPLITWISE_TRANSACTION_ID AS splitwise_transaction_id, "
          "st.SPLITED_AMOUNT AS splited_amount, "
          "COALESCE(st.IS_SETTLED, 0) AS is_settled, "
          "sf.ID AS db_friend_id, "
          "sf.SPLITWISE_FRIEND_ID AS splitwise_friend_id, "
          "sf.NAME AS friend_name "
          "FROM SplitwiseTransactions st "
          "JOIN SplitwiseFriends sf ON sf.ID = st.FRIEND_ID "
          "WHERE st.TRANSACTION_ID IN ($inClause) "
          "ORDER BY st.TRANSACTION_ID, sf.NAME";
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
          'splitedAmount': _toDouble(splitwiseMap['splited_amount']),
          'isSettled': _toDouble(splitwiseMap['is_settled']) == 1,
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
      final amount = _toDouble(rowMap['amount']);
      final transactionType = rowMap['transaction_type']?.toString() ?? '';
      final categoryId = rowMap['category_id']?.toString() ?? '';
      final subCategoryId = rowMap['sub_category_id']?.toString() ?? '';
      final fromAccountId = rowMap['from_account_id']?.toString() ?? '';
      final toAccountId = rowMap['to_account_id']?.toString() ?? '';
      final rewards = _toDouble(rowMap['rewards']);
      final mccCodeId = rowMap['mccCodeId']?.toString();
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
          final baseCapQuery = "SELECT CAP_PERCENTAGE, REWARD_PER_AMOUNT "
              "FROM CreditCardCapDetails "
              "WHERE CREDIT_CARD_ID = $parsedAccountId AND IS_BASE_REWARD_CAP = 1";
          final config = MySqlConfig.fromDotEnv();
          final service = MySqlService();
          await service.connect(config);
          final baseCapResult = await service.executeReadQuery(baseCapQuery);
          final baseCaps = (baseCapResult['rows'] as List? ?? [])
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
          final breakdown = calculateRewardBreakdown(
            amount: amount + await _linkedChargesForTransaction(service, transactionId),
            totalRewards: rewards,
            baseCaps: baseCaps,
          );
          rewardsBase = breakdown.baseRewards;
          rewardsExtra = breakdown.extraRewards;

          rewardsName = await _resolveRewardsNameForTransaction(
            service: service,
            transactionId: transactionId,
            accountId: parsedAccountId,
            baseCaps: baseCaps,
          );
        }
      }

      transactions.add(TransactionModel(
        id: transactionId,
        date: dateText,
        time: timeText,
        description: description,
        amount: amount,
        charges: 0,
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
            _toDouble(Map<String, dynamic>.from(row)['balance']),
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
      final splitwiseSql = "SELECT "
          "st.TRANSACTION_ID AS transaction_id, "
          "st.SPLITWISE_TRANSACTION_ID AS splitwise_transaction_id, "
          "st.SPLITED_AMOUNT AS splited_amount, "
          "COALESCE(st.IS_SETTLED, 0) AS is_settled, "
          "sf.ID AS db_friend_id, "
          "sf.SPLITWISE_FRIEND_ID AS splitwise_friend_id, "
          "sf.NAME AS friend_name "
          "FROM SplitwiseTransactions st "
          "JOIN SplitwiseFriends sf ON sf.ID = st.FRIEND_ID "
          "WHERE st.TRANSACTION_ID IN ($inClause) "
          "ORDER BY st.TRANSACTION_ID, sf.NAME";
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
        final splitwiseFriendId =
            splitwiseMap['splitwise_friend_id']?.toString();
        final dbFriendId = splitwiseMap['db_friend_id']?.toString();
        splitwiseByTransaction.putIfAbsent(transactionId, () => []).add({
          'splitwiseTransactionId':
              splitwiseMap['splitwise_transaction_id']?.toString() ?? '',
          'friendId': splitwiseFriendId ?? dbFriendId ?? '',
          'userId': splitwiseFriendId ?? dbFriendId ?? '',
          'splitwiseUserId': splitwiseFriendId ?? dbFriendId ?? '',
          'friendName': splitwiseMap['friend_name']?.toString() ?? '',
          'splitedAmount': _toDouble(splitwiseMap['splited_amount']),
          'isSettled': _toDouble(splitwiseMap['is_settled']) == 1,
        });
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
      final splitwiseUserIds = splitwiseDetails
          .map((detail) =>
              (detail['splitwiseUserId'] ?? detail['friendId'])?.toString())
          .where((id) => id != null && id.isNotEmpty)
          .cast<String>()
          .toList();

      final accountIdValue =
          (isIncome ? rowMap['to_account_id'] : rowMap['from_account_id'])
              ?.toString();
      final amount = _toDouble(rowMap['amount']);
      final rewards = _toDouble(rowMap['rewards']);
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
          final baseCapQuery = "SELECT CAP_PERCENTAGE, REWARD_PER_AMOUNT "
              "FROM CreditCardCapDetails "
              "WHERE CREDIT_CARD_ID = $parsedAccountId AND IS_BASE_REWARD_CAP = 1";
          final config = MySqlConfig.fromDotEnv();
          final service = MySqlService();
          await service.connect(config);
          final baseCapResult = await service.executeReadQuery(baseCapQuery);
          final baseCaps = (baseCapResult['rows'] as List? ?? [])
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
          final breakdown = calculateRewardBreakdown(
            amount: amount + await _linkedChargesForTransaction(service, transactionId),
            totalRewards: rewards,
            baseCaps: baseCaps,
          );
          rewardsBase = breakdown.baseRewards;
          rewardsExtra = breakdown.extraRewards;

          rewardsName = await _resolveRewardsNameForTransaction(
            service: service,
            transactionId: transactionId,
            accountId: parsedAccountId,
            baseCaps: baseCaps,
          );
        }
      }

      transactions.add(TransactionModel.fromJson({
        'id': rowMap['id'],
        'date': rowMap['date'],
        'description': rowMap['description'] ?? '',
        'amount': rowMap['amount'],
        'rewards': rowMap['rewards'],
        'rewardsBase': rewardsBase,
        'rewardsExtra': rewardsExtra,
        'rewardsName': rewardsName,
        'creditCardCapId': rowMap['credit_card_cap_id']?.toString(),
        'mccCodeId': rowMap['mccCodeId']?.toString(),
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
                  'totalAmount': _toDouble(rowMap['amount']),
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
            -_toDouble(detail['splitedAmount']),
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
                    splitTotal + _toDouble(detail['splitedAmount']),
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
          (total, detail) => total + _toDouble(detail['splitedAmount']),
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
      income: _toDouble(values['total_income']),
      expense: _toDouble(values['total_expense']),
      investment: _toDouble(values['total_investment']),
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
        "  WHERE t.TRANSCATION_TYPE = 3 "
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
      final categoryBudget = _toDouble(rowMap['category_budget']);
      final categoryTypeValue =
          int.tryParse(rowMap['category_type']?.toString() ?? '0') ?? 0;
      final categoryType = categoryTypeValue == 1
          ? 'expense'
          : categoryTypeValue == 2
              ? 'income'
              : 'investment';
      final categoryTotalAmount = _toDouble(rowMap['category_total_amount']);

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
                  budget: _toDouble(rowMap['sub_category_budget']),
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
        final categoryBudget = _toDouble(rowMap['category_budget']);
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
          final subCategoryBudget = _toDouble(rowMap['sub_category_budget']);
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
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }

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
    final id = int.tryParse(creditCardId);
    if (id == null || id <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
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
SELECT t.ID, t.AMOUNT, t.NOTES,
       DATE_FORMAT(DATE_ADD(FROM_UNIXTIME(t.DATE / 1000),
         INTERVAL 330 MINUTE), '%Y-%m-%d') AS transaction_date,
       (SELECT COALESCE(SUM(ch.AMOUNT), 0) FROM Transactions ch
         WHERE ch.NOTES = CONCAT('Charges for ', t.ID)) AS charges
FROM Transactions t
LEFT JOIN Category c ON c.ID = t.CATEGORY_ID
WHERE t.FROM_ACCOUNT_ID = :creditCardId
  AND t.TRANSCATION_TYPE <> 2
  AND (t.NOTES IS NULL OR t.NOTES NOT LIKE 'Charges for %')
  AND (c.CATEGORY_NAME IS NULL OR LOWER(TRIM(c.CATEGORY_NAME)) <> 'charges')
  $idFilter
ORDER BY t.DATE DESC, t.ID DESC
''', {'creditCardId': id});

    final capResult = await service.executeReadQuery('''
SELECT cct.TRANSACTION_ID, cct.CAP_ID, MAX(cct.REWARDS) AS REWARDS,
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

    return (result['rows'] as List? ?? const <dynamic>[]).map((row) {
      final data = Map<String, dynamic>.from(row as Map);
      final txId = data['ID'].toString();
      final amount = _toDouble(data['AMOUNT']);
      final charges = _toDouble(data['charges']);
      final caps = capsByTransaction[txId] ?? const [];
      var stored = 0.0;
      var calculated = 0.0;
      for (final cap in caps) {
        stored += _toDouble(cap['REWARDS']);
        calculated += DirectExpenseService.calculateRewardPoints(
          amount: amount + charges,
          capPercentage: _toDouble(cap['CAP_PERCENTAGE']),
          rewardPerAmount: _toDouble(cap['REWARD_PER_AMOUNT']),
        );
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
      );
    }).toList();
  }

  /// Recomputes REWARDS for each cap row as
  /// floor((amount + charges) / REWARD_PER_AMOUNT) * CAP_PERCENTAGE.
  /// Transactions without a cap row are skipped because no cap can be inferred.
  static Future<({int updated, int skipped})> recalculateCreditCardRewards({
    required String creditCardId,
    required List<String> transactionIds,
  }) async {
    final cardId = int.tryParse(creditCardId);
    if (cardId == null || cardId <= 0) {
      throw ArgumentError('Invalid creditCardId: $creditCardId');
    }
    final ids = transactionIds.map((id) {
      final parsed = int.tryParse(id);
      if (parsed == null || parsed <= 0) {
        throw ArgumentError('Invalid transaction id: $id');
      }
      return parsed;
    }).toList();

    final service = MySqlService();
    await service.connect(MySqlConfig.fromDotEnv());
    var updated = 0;
    var skipped = 0;
    await service.executeWriteQuery('START TRANSACTION');
    try {
      for (final id in ids) {
        final txResult = await service.executeReadQuery('''
SELECT t.AMOUNT,
       (SELECT COALESCE(SUM(ch.AMOUNT), 0) FROM Transactions ch
         WHERE ch.NOTES = CONCAT('Charges for ', t.ID)) AS charges
FROM Transactions t
WHERE t.ID = :id AND t.FROM_ACCOUNT_ID = :cardId
''', {'id': id, 'cardId': cardId});
        final txRows = txResult['rows'] as List? ?? const <dynamic>[];
        if (txRows.isEmpty) {
          skipped++;
          continue;
        }
        final tx = Map<String, dynamic>.from(txRows.first as Map);
        final total = _toDouble(tx['AMOUNT']) + _toDouble(tx['charges']);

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
          final rewards = DirectExpenseService.calculateRewardPoints(
            amount: total,
            capPercentage: _toDouble(cap['CAP_PERCENTAGE']),
            rewardPerAmount: _toDouble(cap['REWARD_PER_AMOUNT']),
          );
          await service.executeWriteQuery('''
UPDATE CreditCardTransactions SET REWARDS = :rewards
WHERE TRANSACTION_ID = :id AND CAP_ID = :capId
''', {'rewards': rewards, 'id': id, 'capId': _toDouble(cap['CAP_ID']).toInt()});
        }
        updated++;
      }
      await service.executeWriteQuery('COMMIT');
    } catch (_) {
      await service.executeWriteQuery('ROLLBACK');
      rethrow;
    }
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

      for (final row in rows) {
        final rowMap = Map<String, dynamic>.from(row as Map);

        final id = rowMap['id']?.toString() ?? '';
        final creditCardIdValue = rowMap['credit_card_id']?.toString() ?? '';
        final capName = rowMap['cap_name']?.toString() ?? '';
        final capTotalAmount = _toDouble(rowMap['cap_total_amount']);
        final capPercentage = _toDouble(rowMap['cap_percentage']);
        final isBaseRewardCap = _toDouble(rowMap['is_base_reward_cap']) == 1;
        final capCurrentAmount = _toDouble(rowMap['cap_current_amount']);
        final capCurrentSpend = _toDouble(rowMap['cap_current_spend']);
        final cardCurrentSpend = _toDouble(rowMap['card_current_spend']);
        final rewardPerAmount = _toDouble(rowMap['reward_per_amount']);
        final totalRewards = _toDouble(rowMap['total_rewards']);

        final remainingAmount = capTotalAmount - capCurrentAmount;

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
            rewardPerAmount: rewardPerAmount > 0
                ? rewardPerAmount
                : DirectExpenseService.defaultRewardPerAmount,
            isBaseRewardCap: isBaseRewardCap,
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
        SELECT ID, CREDIT_CARD_ID, CAP_NAME, CAP_TOTAL_AMOUNT, CAP_PERCENTAGE,
               REWARD_PER_AMOUNT, IS_BASE_REWARD_CAP
        FROM CreditCardCapDetails
        WHERE CREDIT_CARD_ID = $cardId
        ORDER BY CAP_NAME ASC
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
            final total = _toDouble(map['CAP_TOTAL_AMOUNT']);
            final rewardPerAmount = _toDouble(map['REWARD_PER_AMOUNT']);
            return CreditCardCap(
              id: map['ID']?.toString() ?? '',
              creditCardId: map['CREDIT_CARD_ID']?.toString() ?? '',
              capName: map['CAP_NAME']?.toString() ?? '',
              capTotalAmount: total,
              capPercentage: _toDouble(map['CAP_PERCENTAGE']),
              remainingAmount: total,
              rewardPerAmount: rewardPerAmount > 0
                ? rewardPerAmount
                : DirectExpenseService.defaultRewardPerAmount,
              isBaseRewardCap: _toDouble(map['IS_BASE_REWARD_CAP']) == 1,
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
              amount: _toDouble(map['amount']),
              rewards: _toDouble(map['rewards']),
            );
          }(),
      ];
      return (caps: caps, entries: entries);
    } finally {
      await service.disconnect();
    }
  }
}

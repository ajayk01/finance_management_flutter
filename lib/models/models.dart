import '../utils/value_parsing.dart';

// ─── Bank Account ────────────────────────────────────────────
class BankAccount {
  final String id;
  final String name;
  final double balance;
  final double initialBalance;
  final bool isActive;
  final String? logo;

  BankAccount({
    required this.id,
    required this.name,
    required this.balance,
    this.initialBalance = 0,
    this.isActive = true,
    this.logo,
  });

  factory BankAccount.fromJson(Map<String, dynamic> json) => BankAccount(
        id: json['id'].toString(),
        name: json['name'] ?? '',
        balance: parseDouble(json['balance'] ?? json['currentBalance']),
        initialBalance: parseDouble(json['initialBalance']),
        isActive: json['isActive'] ?? true,
        logo: json['logo'],
      );
}

// ─── Credit Card Account ─────────────────────────────────────
class CreditCardAccount {
  final String id;
  final String name;
  final double usedAmount;
  final double totalLimit;
  final double availableCredit;
  final double rewardPoints;
  final bool isActive;
  final String? logo;

  CreditCardAccount({
    required this.id,
    required this.name,
    required this.usedAmount,
    required this.totalLimit,
    this.availableCredit = 0,
    this.rewardPoints = 0,
    this.isActive = true,
    this.logo,
  });

  factory CreditCardAccount.fromJson(Map<String, dynamic> json) =>
      CreditCardAccount(
        id: json['id'].toString(),
        name: json['name'] ?? '',
        usedAmount: parseDouble(json['usedAmount']),
        totalLimit: parseDouble(json['totalLimit']),
        availableCredit: parseDouble(json['availableCredit']),
        rewardPoints: parseDouble(json['rewardPoints']),
        isActive: json['isActive'] ?? true,
        logo: json['logo'],
      );
}

// ─── Investment Account ──────────────────────────────────────
class InvestmentAccount {
  final String id;
  final String name;
  final double totalInvested;
  final double totalWithdraw;

  /// InvestmentAccountDetails.CURRENT_INVESTED
  /// (TOTAL_INVESTED - TOTAL_WITHDRAW, computed by MySQL).
  final double currentInvested;
  final double currentValue;
  final double xirr;
  final bool isActive;

  InvestmentAccount({
    required this.id,
    required this.name,
    this.totalInvested = 0,
    this.totalWithdraw = 0,
    this.currentInvested = 0,
    this.currentValue = 0,
    this.xirr = 0,
    this.isActive = true,
  });

  factory InvestmentAccount.fromJson(Map<String, dynamic> json) =>
      InvestmentAccount(
        id: json['id'].toString(),
        name: json['name'] ?? '',
        totalInvested: parseDouble(json['totalInvested']),
        totalWithdraw: parseDouble(json['totalWithdraw']),
        currentInvested: json['currentInvested'] != null
            ? parseDouble(json['currentInvested'])
            : parseDouble(json['totalInvested']) -
                parseDouble(json['totalWithdraw']),
        currentValue: parseDouble(json['currentValue']),
        xirr: parseDouble(json['xirr']),
        isActive: json['isActive'] ?? true,
      );
}

// ─── IRCTC booking (IRCTCPNRDetails + PNRDetails) ─────────────
class PnrPassenger {
  final String id;
  final String name;

  /// CNF / WL / RAC / PQWL / RLWL / GNWL / CAN ...
  final String status;
  final String? coach;

  /// Berth number when confirmed, else the WL/RAC number.
  final String? seatNumber;

  /// Berth code once a berth is allotted: LB / MB / UB / SL / SU, or a seat
  /// code such as WS (PNRDetails.BERTH_TYPE).
  final String? berthType;

  const PnrPassenger({
    required this.id,
    required this.name,
    required this.status,
    this.coach,
    this.seatNumber,
    this.berthType,
  });

  static const _berthNames = {
    'LB': 'Lower',
    'MB': 'Middle',
    'UB': 'Upper',
    'SL': 'Side Lower',
    'SU': 'Side Upper',
    'SM': 'Side Middle',
    'WS': 'Window',
    'MS': 'Middle Seat',
    'AS': 'Aisle',
  };

  /// "Middle", "Side Upper"...; the raw code when unknown, null when none.
  String? get berthTypeLabel {
    final code = berthType?.trim().toUpperCase() ?? '';
    if (code.isEmpty) return null;
    return _berthNames[code] ?? code;
  }

  String get statusUpper => status.trim().toUpperCase();
  bool get isConfirmed => statusUpper == 'CNF' || statusUpper == 'CONFIRMED';

  /// CAN / CANCELLED, or "CAN/MOD" as Indian Railways reports it.
  bool get isCancelled => statusUpper.startsWith('CAN');
  bool get isRac => statusUpper == 'RAC';
  bool get isWaitlisted => statusUpper.contains('WL');

  /// "Confirmed", "RAC 4", "Waiting List WL 12", "Cancelled".
  String get statusLabel {
    if (isConfirmed) return 'Confirmed';
    if (isCancelled) return 'Cancelled';
    final seat = seatNumber?.trim() ?? '';
    // SEAT_NUMBER may hold "12" or already "WL12".
    final number = seat.replaceFirst(RegExp(r'^[A-Za-z]+\s*'), '');
    final code = number.isEmpty ? statusUpper : '$statusUpper $number';
    return isWaitlisted ? 'Waiting List $code' : code;
  }

  /// Higher is worse; used to pick the status shown for a whole booking.
  int get severity {
    if (isConfirmed) return 0;
    if (isRac) return 1;
    if (isWaitlisted) return 2;
    if (isCancelled) return -1;
    return 1;
  }
}

class IrctcBooking {
  final String pnr;
  final String? purpose;
  final DateTime? bookingDate;
  final DateTime? journeyDate;
  final String? expenseTransactionId;
  final int? trainNo;
  final String? trainName;
  final String? departureStation;
  final DateTime? departureTime;
  final String? arrivalStation;
  final DateTime? arrivalTime;

  /// IRCTCPNRDetails.CHART_PREPARED.
  final bool chartPrepared;
  final List<PnrPassenger> passengers;

  const IrctcBooking({
    required this.pnr,
    this.purpose,
    this.bookingDate,
    this.journeyDate,
    this.expenseTransactionId,
    this.trainNo,
    this.trainName,
    this.departureStation,
    this.departureTime,
    this.arrivalStation,
    this.arrivalTime,
    this.chartPrepared = false,
    this.passengers = const [],
  });

  /// Departure time when known, else the journey date.
  DateTime? get startsAt => departureTime ?? journeyDate;

  /// True when every passenger is cancelled; a partly cancelled ticket is
  /// still a live journey.
  bool get isCancelled =>
      passengers.isNotEmpty && passengers.every((p) => p.isCancelled);

  /// Upcoming until the end of the travel day (or arrival, if later).
  /// A cancelled ticket is never upcoming.
  bool isUpcoming(DateTime now) {
    if (isCancelled) return false;
    final start = startsAt;
    if (start == null) return false;
    final endOfDay = DateTime(start.year, start.month, start.day, 23, 59, 59);
    final end = arrivalTime != null && arrivalTime!.isAfter(endOfDay)
        ? arrivalTime!
        : endOfDay;
    return !end.isBefore(now);
  }

  /// Train number padded to 5 digits (special trains start with 0).
  String get trainNoLabel =>
      trainNo == null ? '' : trainNo.toString().padLeft(5, '0');

  String get trainTitle =>
      [trainNoLabel, trainName ?? ''].where((s) => s.isNotEmpty).join(' ');

  /// The status for the whole booking: the worst status among the
  /// passengers who are not cancelled (cancelled only if everyone is).
  PnrPassenger? get headlinePassenger {
    if (passengers.isEmpty) return null;
    final active = passengers.where((p) => !p.isCancelled).toList();
    if (active.isEmpty) return passengers.first;
    active.sort((a, b) => b.severity.compareTo(a.severity));
    return active.first;
  }

  String? get coach {
    for (final p in passengers) {
      final c = p.coach?.trim() ?? '';
      if (c.isNotEmpty) return c;
    }
    return null;
  }
}

// ─── Investment account transaction (any type touching the account) ──
class InvestmentTransaction {
  final String id;
  final DateTime date;
  final double amount;

  /// Raw TRANSCATION_TYPE: 1 expense, 2 income, 3 transfer, 4 investment,
  /// 5 investment withdrawal.
  final int transactionType;

  /// True when money left the investment account (it is FROM_ACCOUNT_ID).
  final bool isOutflow;
  final String counterpartyAccountName;
  final String categoryName;
  final String notes;

  const InvestmentTransaction({
    required this.id,
    required this.date,
    required this.amount,
    required this.transactionType,
    required this.isOutflow,
    required this.counterpartyAccountName,
    required this.categoryName,
    required this.notes,
  });

  String get typeLabel => switch (transactionType) {
        1 => 'Expense',
        2 => 'Income',
        3 => 'Transfer',
        4 => isOutflow ? 'Investment out' : 'Deposit',
        5 => 'Withdrawal',
        _ => 'Other',
      };
}

// ─── Transaction ─────────────────────────────────────────────
class TransactionModel {
  final String id;
  final String date;
  final String? time;
  final String description;
  final double amount;
  final double charges;
  final double rewards;
  final double rewardsBase;
  final double rewardsExtra;
  final String rewardsName;
  final String type;
  final String? category;
  final String? subCategory;
  final String? accountId;
  final String? accountName;
  final String? categoryId;
  final String? subCategoryId;
  final String? investmentAccountId;
  final String? investmentAccountName;
  final List<dynamic>? splitwiseDetails;
  final String? splitwiseGroupId;
  final List<dynamic>? splitwiseUserIds;
  final bool includeSplitwise;
  final String? splitType;
  final String? mccCodeId;
  final String? mccLocationId;
  final String? creditCardCapId;
  final String? fromAccountId;
  final String? toAccountId;

  TransactionModel({
    required this.id,
    required this.date,
    this.time,
    required this.description,
    required this.amount,
    this.charges = 0,
    this.rewards = 0,
    this.rewardsBase = 0,
    this.rewardsExtra = 0,
    this.rewardsName = '',
    required this.type,
    this.category,
    this.subCategory,
    this.accountId,
    this.accountName,
    this.categoryId,
    this.subCategoryId,
    this.investmentAccountId,
    this.investmentAccountName,
    this.splitwiseDetails,
    this.splitwiseGroupId,
    this.splitwiseUserIds,
    this.includeSplitwise = false,
    this.splitType,
    this.mccCodeId,
    this.mccLocationId,
    this.creditCardCapId,
    this.fromAccountId,
    this.toAccountId,
  });

  factory TransactionModel.fromJson(Map<String, dynamic> json) {
    String date = (json['date'] ?? '').toString();
    String? time = json['time']?.toString();

    final normalized = _normalizeDateAndTime(date, time);
    date = normalized.date;
    time = normalized.time;

    return TransactionModel(
      id: json['id'].toString(),
      date: date,
      time: time,
      description: json['description'] ?? '',
      amount: parseDouble(json['amount']),
      charges: parseDouble(json['charges']),
      rewards: parseDouble(json['rewards']),
      rewardsBase: parseDouble(json['rewardsBase']),
      rewardsExtra: parseDouble(json['rewardsExtra']),
      rewardsName: json['rewardsName']?.toString() ?? '',
      type: json['type'] ?? '',
      category: json['category'],
      subCategory: json['subCategory'],
      accountId: json['accountId']?.toString(),
      accountName: json['accountName'],
      categoryId: json['categoryId']?.toString(),
      subCategoryId: json['subCategoryId']?.toString(),
      investmentAccountId: json['investmentAccountId']?.toString(),
      investmentAccountName: json['investmentAccountName'],
      splitwiseDetails:
          json['splitwiseDetails'] is List ? json['splitwiseDetails'] : null,
      splitwiseGroupId: json['splitwiseGroupId']?.toString(),
      splitwiseUserIds:
          json['splitwiseUserIds'] is List ? json['splitwiseUserIds'] : null,
      includeSplitwise: json['includeSplitwise'] == true,
      splitType: json['splitType']?.toString(),
      mccCodeId: json['mccCodeId']?.toString(),
      mccLocationId: json['mccLocationId']?.toString(),
      creditCardCapId: json['creditCardCapId']?.toString(),
      fromAccountId: json['fromAccountId']?.toString(),
      toAccountId: json['toAccountId']?.toString(),
    );
  }

  static ({String date, String? time}) _normalizeDateAndTime(
    String date,
    String? time,
  ) {
    // Accept epoch timestamps from backend (seconds or milliseconds).
    final epochDate = int.tryParse(date);
    if (epochDate != null) {
      final dt = _epochToLocalDateTime(epochDate);
      return (date: _formatDate(dt), time: _formatTime(dt));
    }

    // If date already contains full date-time, parse and normalize to local.
    if (date.contains('T') || date.contains(' ')) {
      final parsed = DateTime.tryParse(date);
      if (parsed != null) {
        final local = parsed.toLocal();
        return (date: _formatDate(local), time: _formatTime(local));
      }

      // Fallback for non-ISO forms like "yyyy-MM-dd HH:mm:ss".
      if (time == null && date.contains(' ')) {
        final parts = date.split(' ');
        date = parts.first;
        time = parts.sublist(1).join(' ');
      }
    }

    if (time == null || time.trim().isEmpty) {
      return (date: date, time: null);
    }

    final normalizedTime = _normalizeTimeWithDate(date, time);
    if (normalizedTime != null) {
      return (date: normalizedTime.date, time: normalizedTime.time);
    }

    // Keep human-entered plain times ("HH:mm", "hh:mm a") as-is.
    return (date: date, time: time.trim());
  }

  static DateTime _epochToLocalDateTime(int epoch) {
    final isMilliseconds = epoch.abs() > 9999999999;
    return DateTime.fromMillisecondsSinceEpoch(
      isMilliseconds ? epoch : epoch * 1000,
      isUtc: true,
    ).toLocal();
  }

  static ({String date, String time})? _normalizeTimeWithDate(
    String date,
    String time,
  ) {
    final trimmed = time.trim();

    // If time already carries timezone/ISO markers, parse with date and convert.
    if (trimmed.contains('Z') ||
        trimmed.contains('+') ||
        trimmed.contains('-') ||
        trimmed.contains('T')) {
      final attempt = DateTime.tryParse('${date}T$trimmed');
      if (attempt != null) {
        final local = attempt.toLocal();
        return (date: _formatDate(local), time: _formatTime(local));
      }
      final direct = DateTime.tryParse(trimmed);
      if (direct != null) {
        final local = direct.toLocal();
        return (date: _formatDate(local), time: _formatTime(local));
      }
    }

    // Trim seconds/millis for standard HH:mm(:ss[.sss]) inputs.
    final timeOnlyMatch =
        RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?$').firstMatch(trimmed);
    if (timeOnlyMatch != null) {
      final h = (int.tryParse(timeOnlyMatch.group(1)!) ?? 0)
          .toString()
          .padLeft(2, '0');
      final m = timeOnlyMatch.group(2)!;
      return (date: date, time: '$h:$m');
    }

    return null;
  }

  static String _formatDate(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }

  static String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

// ─── Category ────────────────────────────────────────────────
class Category {
  final String id;
  final String name;
  final double budget;
  final String type;
  final double amount;
  final List<SubCategory> subCategories;

  Category({
    required this.id,
    required this.name,
    this.budget = 0,
    this.type = '',
    this.amount = 0,
    this.subCategories = const [],
  });

  factory Category.fromJson(Map<String, dynamic> json) => Category(
        id: json['id'].toString(),
        name: json['name'] ?? '',
        budget: parseDouble(json['budget']),
        type: json['type'] ?? '',
        subCategories: (json['subCategories'] as List?)
                ?.map((s) => SubCategory.fromJson(s))
                .toList() ??
            [],
      );
}

// ─── SubCategory ─────────────────────────────────────────────
class SubCategory {
  final String id;
  final String categoryId;
  final String name;
  final double budget;

  SubCategory({
    required this.id,
    this.categoryId = '',
    required this.name,
    this.budget = 0,
  });

  factory SubCategory.fromJson(Map<String, dynamic> json) => SubCategory(
        id: json['id'].toString(),
        categoryId: json['categoryId'].toString(),
        name: json['name'] ?? '',
        budget: parseDouble(json['budget']),
      );
}

// ─── Credit Card Cap ─────────────────────────────────────────
class CreditCardCap {
  final String id;
  final String creditCardId;
  final String capName;
  final double capTotalAmount;
  final double capPercentage;
  final double capCurrentAmount;
  final double capCurrentSpend;
  final double cardCurrentSpend;
  final double remainingAmount;
  final double totalRewards;
  final double rewardPerAmount;
  final bool isBaseRewardCap;

  /// Combined reward cap (CombinedCreditCardRewardDetails) this cap shares
  /// its reward limit with; null when the cap is not part of one.
  final String? combinedRewardCapId;
  final String combinedRewardCapName;

  /// Reward points limit shared by every cap linked to the combined cap.
  final double combinedRewardCapTotal;

  /// Points earned this statement by all caps linked to the combined cap.
  final double combinedCurrentAmount;

  bool get isCombinedRewardCap => combinedRewardCapId != null;

  double get combinedRemainingAmount =>
      combinedRewardCapTotal - combinedCurrentAmount;

  CreditCardCap({
    required this.id,
    required this.creditCardId,
    required this.capName,
    required this.capTotalAmount,
    required this.capPercentage,
    this.capCurrentAmount = 0,
    this.capCurrentSpend = 0,
    this.cardCurrentSpend = 0,
    this.remainingAmount = 0,
    this.totalRewards = 0,
    this.rewardPerAmount = 100,
    this.isBaseRewardCap = false,
    this.combinedRewardCapId,
    this.combinedRewardCapName = '',
    this.combinedRewardCapTotal = 0,
    this.combinedCurrentAmount = 0,
  });

  factory CreditCardCap.fromJson(Map<String, dynamic> json) => CreditCardCap(
        id: json['id'].toString(),
        creditCardId: json['creditCardId'].toString(),
        capName: json['capName'] ?? '',
        capTotalAmount: parseDouble(json['capTotalAmount']),
        capPercentage: parseDouble(json['capPercentage']),
        capCurrentAmount: parseDouble(json['capCurrentAmount']),
        capCurrentSpend: parseDouble(json['capCurrentSpend']),
        cardCurrentSpend: parseDouble(json['cardCurrentSpend']),
        remainingAmount: parseDouble(json['remainingAmount']),
        totalRewards: parseDouble(json['totalRewards']),
        rewardPerAmount: parseDouble(json['rewardPerAmount'] ?? 100),
        isBaseRewardCap: parseDouble(json['isBaseRewardCap']) == 1,
        combinedRewardCapId: json['combinedRewardCapId']?.toString(),
        combinedRewardCapName: json['combinedRewardCapName'] ?? '',
        combinedRewardCapTotal: parseDouble(json['combinedRewardCapTotal']),
        combinedCurrentAmount: parseDouble(json['combinedCurrentAmount']),
      );
}

// ─── Combined Credit Card Reward Cap ─────────────────────────
/// A reward cap shared by several [CreditCardCap]s of one card
/// (CombinedCreditCardRewardDetails).
class CombinedRewardCap {
  final String id;
  final String creditCardId;
  final String name;
  final double combinedRewardCap;

  const CombinedRewardCap({
    required this.id,
    required this.creditCardId,
    required this.name,
    required this.combinedRewardCap,
  });
}

class RewardRedemptionMethod {
  const RewardRedemptionMethod({
    required this.id,
    required this.name,
    required this.valuePerPoint,
    required this.charges,
    required this.maxPercentage,
  });

  final String id;
  final String name;
  final int valuePerPoint;
  final int charges;
  final int maxPercentage;

  bool get isStatementRedemption {
    final normalized =
        name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return normalized == 'statement credit' ||
        normalized == 'statement transfer';
  }

  factory RewardRedemptionMethod.fromJson(Map<String, dynamic> json) =>
      RewardRedemptionMethod(
        id: json['ID'].toString(),
        name: json['REDEMPTION_NAME'] as String,
        valuePerPoint: parseDouble(json['VALUE_PER_POINT']).toInt(),
        charges: parseDouble(json['CHARGES']).toInt(),
        maxPercentage: parseDouble(json['MAX_REDEMPTION_PERCENTAGE']).toInt(),
      );
}

// ─── Splitwise Group ─────────────────────────────────────────
class SplitwiseGroup {
  final String id;
  final String name;
  final List<SplitwiseMember> members;

  SplitwiseGroup({
    required this.id,
    required this.name,
    required this.members,
  });

  factory SplitwiseGroup.fromJson(Map<String, dynamic> json) => SplitwiseGroup(
        id: json['id'].toString(),
        name: json['name'] ?? '',
        members: (json['members'] as List? ?? [])
            .map((m) => SplitwiseMember.fromJson(m))
            .toList(),
      );
}

class SplitwiseMember {
  final String id;
  final String friendId;
  final String name;

  SplitwiseMember({
    required this.id,
    required this.friendId,
    required this.name,
  });

  factory SplitwiseMember.fromJson(Map<String, dynamic> json) =>
      SplitwiseMember(
        id: json['id'].toString(),
        friendId: json['friendId'].toString(),
        name: json['name'] ?? '',
      );
}

import 'statement_period.dart';

/// Points one transaction earned on caps linked to a combined reward cap
/// (summed over the linked caps it has rows on).
class CombinedCapRewardRow {
  const CombinedCapRewardRow({
    required this.transactionId,
    required this.dateMs,
    required this.rewards,
  });

  final int transactionId;

  /// Transactions.DATE (epoch milliseconds).
  final int dateMs;
  final double rewards;
}

/// Calendar date in IST of a Transactions.DATE value, matching the
/// `DATE_ADD(FROM_UNIXTIME(DATE / 1000), INTERVAL 330 MINUTE)` used in SQL.
DateTime istDate(int epochMs) {
  final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
      .add(const Duration(minutes: 330));
  return DateTime(ist.year, ist.month, ist.day);
}

/// A combined reward cap (CombinedCreditCardRewardDetails) with the reward
/// rows of every cap linked to it. The limit applies per billing statement:
/// once the linked caps' points in a statement reach [limit], further
/// transactions in that statement earn 0 on the linked caps.
class CombinedRewardCapLimit {
  const CombinedRewardCapLimit({
    required this.id,
    required this.name,
    required this.limit,
    required this.billDay,
    required this.rows,
  });

  final int id;
  final String name;
  final double limit;

  /// Card bill generation day; null means no statement cycle, so the limit
  /// cannot be applied.
  final int? billDay;
  final List<CombinedCapRewardRow> rows;

  StatementPeriod? statementFor(int dateMs) {
    final day = billDay;
    if (day == null || day < 1 || day > 31) return null;
    return StatementPeriod.forDate(istDate(dateMs), day);
  }

  /// Points earned on the linked caps in the same statement by transactions
  /// before this one (earlier date, or same date and lower id).
  double usedBefore({required int transactionId, required int dateMs}) {
    final statement = statementFor(dateMs);
    if (statement == null) return 0;
    var used = 0.0;
    for (final row in rows) {
      if (row.transactionId == transactionId) continue;
      final earlier = row.dateMs < dateMs ||
          (row.dateMs == dateMs && row.transactionId < transactionId);
      if (earlier && statement.contains(istDate(row.dateMs))) {
        used += row.rewards;
      }
    }
    return used;
  }

  /// Rewards to store for [calculated] points of one transaction, and a note
  /// when the combined limit reduced them.
  ({int rewards, String? note}) apply({
    required int calculated,
    required int transactionId,
    required int dateMs,
  }) {
    final statement = statementFor(dateMs);
    if (calculated <= 0 || limit <= 0 || statement == null) {
      return (rewards: calculated, note: null);
    }
    final used = usedBefore(transactionId: transactionId, dateMs: dateMs);
    final remaining = (limit - used).floor();
    final capText = 'Combined cap "$name" (${limit.toStringAsFixed(0)} pts) '
        'for statement ${statement.label}';
    if (remaining <= 0) {
      return (
        rewards: 0,
        note: _fit('$capText already reached '
            '(${used.toStringAsFixed(0)} pts used). '
            'Calculated $calculated pts, set to 0.'),
      );
    }
    if (calculated > remaining) {
      return (
        rewards: remaining,
        note: _fit('$capText reached on this transaction: '
            'credited $remaining of $calculated calculated pts.'),
      );
    }
    return (rewards: calculated, note: null);
  }

  /// CreditCardTransactions.NOTES is varchar(255).
  static String _fit(String note) =>
      note.length <= 255 ? note : '${note.substring(0, 252)}...';
}

import '../services/credit_card_statement_parser.dart';

/// A transaction on a credit card as recorded in the database, for
/// comparison with a statement.
class StatementDbTransaction {
  const StatementDbTransaction({
    required this.id,
    required this.date,
    required this.description,
    required this.amount,
    required this.isCredit,
    required this.rewards,
    required this.type,
    this.category,
    this.capIds = const {},
    this.chargesForId,
  });

  final String id;

  /// Transaction date in IST (midnight).
  final DateTime date;
  final String description;

  /// Always positive; see [isCredit] for the direction.
  final double amount;

  /// Money into the card (bill payments, refunds): the card is the
  /// transaction's TO account.
  final bool isCredit;
  final double rewards;

  /// expense / income / transfer / investment.
  final String type;
  final String? category;

  /// Reward caps this transaction's points are recorded under.
  final Set<int> capIds;

  /// For a charges row ("Charges for <id>"), the id of the transaction it
  /// belongs to.
  final String? chargesForId;
}

/// One CreditCardTransactions row of a transaction: the points earned under
/// one reward cap.
class TransactionRewardEntry {
  const TransactionRewardEntry({
    required this.capId,
    required this.capName,
    required this.rewards,
  });

  /// Null only for legacy rows saved without a cap.
  final int? capId;
  final String capName;
  final double rewards;
}

enum ReconciliationStatus {
  matched('Matched'),
  combined('Combined in DB'),
  split('Bill + charges in DB'),
  inProgram('In bonus program'),
  rewardsMismatch('Rewards differ'),
  amountMismatch('Amount differs'),
  onlyInPdf('Missing in DB'),
  onlyInDb('Not in statement');

  const ReconciliationStatus(this.label);
  final String label;

  bool get isIssue =>
      this != ReconciliationStatus.matched &&
      this != ReconciliationStatus.combined &&
      this != ReconciliationStatus.split &&
      this != ReconciliationStatus.inProgram;
}

/// Part of a statement bonus program placed on one transaction row.
class BonusShare {
  const BonusShare({
    required this.program,
    required this.points,
    required this.manual,
  });

  final StatementBonusProgram program;

  /// Points of [program] placed on this row (all of them unless the program
  /// was traced across several rows).
  final double points;

  /// Placed by the user rather than traced from the database points.
  final bool manual;
}

/// One statement row next to its database transaction. Either side can be
/// missing.
class ReconciliationRow {
  const ReconciliationRow({
    this.pdf,
    this.db,
    required this.status,
    this.combinedCount = 1,
    this.bonuses = const [],
    this.dbParts = const [],
    this.program,
    this.rewardsComparable = true,
  });

  final StatementPdfTransaction? pdf;
  final StatementDbTransaction? db;
  final ReconciliationStatus status;

  /// Charges rows linked to [db] ("Charges for <id>") that the statement
  /// prints as part of the same line.
  final List<StatementDbTransaction> dbParts;

  /// Bonus program whose total holds this row's points: the statement prints
  /// no points on the row, and the program covers the DB caps the row's
  /// points are recorded under. The comparison then happens per program.
  final StatementBonusProgram? program;

  /// False when the statement prints no per-transaction points (no REWARDS
  /// column), so a 0 on the statement side means "unknown", not "zero".
  final bool rewardsComparable;

  /// [db] plus [dbParts].
  List<StatementDbTransaction> get dbAll => db == null ? const [] : [db!, ...dbParts];

  double get dbAmount => dbAll.fold<double>(0, (sum, t) => sum + t.amount);
  double get dbRewards => dbAll.fold<double>(0, (sum, t) => sum + t.rewards);

  /// For [ReconciliationStatus.combined]: how many statement rows the single
  /// [db] transaction covers (e.g. a fee and its GST lines).
  final int combinedCount;

  /// Statement bonus program points placed on this row.
  final List<BonusShare> bonuses;

  double get bonusPoints =>
      bonuses.fold<double>(0, (sum, share) => sum + share.points);

  /// The statement's points for this transaction: the row's own points plus
  /// the bonus program points placed on it. Null without a statement row.
  double? get pdfRewards => pdf == null ? null : pdf!.rewards + bonusPoints;

  /// Database points minus [pdfRewards] (0 when a side is missing).
  double get rewardsGap =>
      pdf != null && db != null ? dbRewards - pdfRewards! : 0;

  DateTime get date => pdf?.date ?? db!.date;

  bool get _paired =>
      pdf != null && db != null && status != ReconciliationStatus.combined;

  bool get amountDiffers =>
      _paired && (pdf!.amount - dbAmount).abs() >= 0.01;

  bool get rewardsDiffer =>
      _paired &&
      rewardsComparable &&
      program == null &&
      rewardsGap.abs() >= 1;

  /// Copy with the given changes and the status recomputed.
  ReconciliationRow _update({
    List<BonusShare>? bonuses,
    StatementBonusProgram? program,
  }) {
    final next = ReconciliationRow(
      pdf: pdf,
      db: db,
      status: status,
      combinedCount: combinedCount,
      bonuses: bonuses ?? this.bonuses,
      dbParts: dbParts,
      program: program ?? this.program,
      rewardsComparable: rewardsComparable,
    );
    return ReconciliationRow(
      pdf: pdf,
      db: db,
      status: _pairStatus(next),
      combinedCount: combinedCount,
      bonuses: next.bonuses,
      dbParts: dbParts,
      program: next.program,
      rewardsComparable: rewardsComparable,
    );
  }

  ReconciliationRow _withBonus(BonusShare share) =>
      _update(bonuses: [...bonuses, share]);
}

/// Status of a row from its sides and points (rows already known to be
/// combined, or one-sided, keep their status).
ReconciliationStatus _pairStatus(ReconciliationRow row) {
  if (row.pdf == null) return ReconciliationStatus.onlyInDb;
  if (row.db == null) return ReconciliationStatus.onlyInPdf;
  if (row.status == ReconciliationStatus.combined) return row.status;
  if (row.amountDiffers) return ReconciliationStatus.amountMismatch;
  if (row.rewardsDiffer) return ReconciliationStatus.rewardsMismatch;
  if (row.program != null) return ReconciliationStatus.inProgram;
  if (row.dbParts.isNotEmpty) return ReconciliationStatus.split;
  return ReconciliationStatus.matched;
}

/// Pairs statement rows with database transactions.
///
/// 1. Same direction and amount, dated at most [maxDayGap] days apart (the
///    closest date wins).
/// 2. A database transaction plus its linked charges rows ("Charges for
///    <id>") equal to one statement row, same direction, at most [maxDayGap]
///    days apart: the bank prints a bill and its convenience fee as one line.
/// 3. One database transaction equal to the sum of two or more statement rows
///    of the same direction on one date within [maxDayGap] days: the bank
///    prints a fee and its CGST/SGST separately while the database keeps one
///    "Charges" entry.
/// 4. Same direction, dated at most a day apart, amounts within 10%: flagged
///    as an amount mismatch.
///
/// Statement bonus programs ([bonusPrograms], from the "Rewards Program
/// Points Summary") are then placed on the transaction rows they belong to,
/// adding to the row's own points ([ReconciliationRow.pdfRewards]):
/// - programs in [assignedBonus] go on the statement row the user chose;
/// - each other program goes on the row (or up to 4 rows together) whose
///   database points exceed the statement row's points by the program's
///   points (within 1), since the database records bonuses on the
///   transaction. Programs that fit no row stay unplaced;
/// - a program in [programCaps] instead covers every paired row that has no
///   points of its own and whose DB points sit under one of the given caps
///   (programs like "Rewards on Phonepe UPI" that span many transactions).
///   Those rows get [ReconciliationStatus.inProgram].
///
/// With [compareRowRewards] false (the statement has no REWARDS column),
/// reward points are not compared per row.
///
/// Unpaired database transactions are reported only when they fall inside
/// [periodStart]..[periodEnd] (inclusive), so the padding used when fetching
/// does not show up as noise.
List<ReconciliationRow> reconcileStatement({
  required List<StatementPdfTransaction> pdfRows,
  required List<StatementDbTransaction> dbRows,
  required DateTime periodStart,
  required DateTime periodEnd,
  List<StatementBonusProgram> bonusPrograms = const [],
  Map<StatementBonusProgram, StatementPdfTransaction> assignedBonus = const {},
  Map<StatementBonusProgram, Set<int>> programCaps = const {},
  bool compareRowRewards = true,
  int maxDayGap = 3,
}) {
  final pairs = <int, int>{}; // pdf index -> db index
  final parts = <int, List<int>>{}; // pdf index -> linked charges db indexes
  final combinedSize = <int, int>{}; // db index -> statement rows it covers
  final usedDb = <int>{};

  int dayGap(DateTime a, DateTime b) =>
      DateTime.utc(a.year, a.month, a.day)
          .difference(DateTime.utc(b.year, b.month, b.day))
          .inDays
          .abs();

  void pairPass(
    bool Function(StatementPdfTransaction, StatementDbTransaction) eligible,
    double Function(StatementPdfTransaction, StatementDbTransaction) cost,
  ) {
    for (var p = 0; p < pdfRows.length; p++) {
      if (pairs.containsKey(p)) continue;
      final pdf = pdfRows[p];
      int? best;
      var bestCost = double.infinity;
      for (var d = 0; d < dbRows.length; d++) {
        if (usedDb.contains(d)) continue;
        final db = dbRows[d];
        if (pdf.isCredit != db.isCredit || !eligible(pdf, db)) continue;
        final c = cost(pdf, db);
        if (c < bestCost) {
          bestCost = c;
          best = d;
        }
      }
      if (best != null) {
        pairs[p] = best;
        usedDb.add(best);
      }
    }
  }

  void combinedPass() {
    for (var d = 0; d < dbRows.length; d++) {
      if (usedDb.contains(d)) continue;
      final db = dbRows[d];
      final byDate = <DateTime, List<int>>{};
      for (var p = 0; p < pdfRows.length; p++) {
        final pdf = pdfRows[p];
        if (pairs.containsKey(p) ||
            pdf.isCredit != db.isCredit ||
            dayGap(pdf.date, db.date) > maxDayGap) {
          continue;
        }
        byDate.putIfAbsent(pdf.date, () => []).add(p);
      }
      for (final group in byDate.values) {
        if (group.length < 2) continue;
        final total =
            group.fold<double>(0, (sum, p) => sum + pdfRows[p].amount);
        if ((total - db.amount).abs() >= 0.01) continue;
        for (final p in group) {
          pairs[p] = d;
        }
        usedDb.add(d);
        combinedSize[d] = group.length;
        break;
      }
    }
  }

  void chargesPass() {
    final chargesOf = <int, List<int>>{};
    for (var c = 0; c < dbRows.length; c++) {
      final baseId = dbRows[c].chargesForId;
      if (baseId == null) continue;
      final base = dbRows.indexWhere((t) => t.id == baseId);
      if (base >= 0) chargesOf.putIfAbsent(base, () => []).add(c);
    }
    for (var p = 0; p < pdfRows.length; p++) {
      if (pairs.containsKey(p)) continue;
      final pdf = pdfRows[p];
      for (final entry in chargesOf.entries) {
        final d = entry.key;
        final charges = entry.value;
        if (usedDb.contains(d) || charges.any(usedDb.contains)) continue;
        final db = dbRows[d];
        if (pdf.isCredit != db.isCredit ||
            dayGap(pdf.date, db.date) > maxDayGap) {
          continue;
        }
        final total = charges.fold<double>(
            db.amount, (sum, c) => sum + dbRows[c].amount);
        if ((total - pdf.amount).abs() >= 0.01) continue;
        pairs[p] = d;
        parts[p] = charges;
        usedDb
          ..add(d)
          ..addAll(charges);
        break;
      }
    }
  }

  pairPass(
    (pdf, db) =>
        (pdf.amount - db.amount).abs() < 0.01 &&
        dayGap(pdf.date, db.date) <= maxDayGap,
    (pdf, db) =>
        dayGap(pdf.date, db.date) * 1000 + (pdf.rewards - db.rewards).abs(),
  );
  chargesPass();
  combinedPass();
  pairPass(
    (pdf, db) =>
        dayGap(pdf.date, db.date) <= 1 &&
        (pdf.amount - db.amount).abs() <= pdf.amount * 0.10,
    (pdf, db) => (pdf.amount - db.amount).abs(),
  );

  final rows = <ReconciliationRow>[];
  for (var p = 0; p < pdfRows.length; p++) {
    final pdf = pdfRows[p];
    final d = pairs[p];
    final combined = d == null ? null : combinedSize[d];
    final row = ReconciliationRow(
      pdf: pdf,
      db: d == null ? null : dbRows[d],
      status: combined != null
          ? ReconciliationStatus.combined
          : ReconciliationStatus.matched,
      combinedCount: combined ?? 1,
      dbParts: [for (final c in parts[p] ?? const <int>[]) dbRows[c]],
      rewardsComparable: compareRowRewards,
    );
    rows.add(row._update());
  }

  final start = DateTime(periodStart.year, periodStart.month, periodStart.day);
  final end = DateTime(periodEnd.year, periodEnd.month, periodEnd.day);
  for (var d = 0; d < dbRows.length; d++) {
    if (usedDb.contains(d)) continue;
    final date = dbRows[d].date;
    if (date.isBefore(start) || date.isAfter(end)) continue;
    rows.add(
        ReconciliationRow(db: dbRows[d], status: ReconciliationStatus.onlyInDb));
  }

  rows.sort((a, b) => a.date.compareTo(b.date));
  _placeBonusPrograms(rows, bonusPrograms, assignedBonus, programCaps);
  return rows;
}

/// Largest number of rows tried together for one traced bonus program.
const _maxRowsPerBonus = 4;

void _placeBonusPrograms(
  List<ReconciliationRow> rows,
  List<StatementBonusProgram> programs,
  Map<StatementBonusProgram, StatementPdfTransaction> assigned,
  Map<StatementBonusProgram, Set<int>> programCaps,
) {
  for (final entry in assigned.entries) {
    if (!programs.contains(entry.key)) continue;
    final i = rows.indexWhere((r) => identical(r.pdf, entry.value));
    if (i < 0) continue;
    rows[i] = rows[i]._withBonus(BonusShare(
        program: entry.key, points: entry.key.points, manual: true));
  }

  final grouped = {
    for (final entry in programCaps.entries)
      if (programs.contains(entry.key) &&
          !assigned.containsKey(entry.key) &&
          entry.value.isNotEmpty)
        entry.key: entry.value,
  };
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (row.pdf == null ||
        row.db == null ||
        row.status == ReconciliationStatus.combined ||
        row.pdf!.rewards != 0 ||
        row.bonuses.isNotEmpty) {
      continue;
    }
    final caps = {for (final t in row.dbAll) ...t.capIds};
    for (final entry in grouped.entries) {
      if (caps.any(entry.value.contains)) {
        rows[i] = row._update(program: entry.key);
        break;
      }
    }
  }

  final traced = [
    ...programs.where((p) =>
        p.points > 0 && !assigned.containsKey(p) && !grouped.containsKey(p))
  ]..sort((a, b) => b.points.compareTo(a.points));
  for (final program in traced) {
    final candidates = [
      for (var i = 0; i < rows.length; i++)
        if (rows[i].status == ReconciliationStatus.rewardsMismatch &&
            rows[i].rewardsGap > 0)
          i,
    ];
    final picked = _subsetMatching(
        candidates, (i) => rows[i].rewardsGap, program.points);
    if (picked == null) continue;
    // With several rows, each gets its own gap; the last absorbs rounding.
    var left = program.points;
    for (var k = 0; k < picked.length; k++) {
      final i = picked[k];
      final share = k == picked.length - 1 ? left : rows[i].rewardsGap;
      left -= share;
      rows[i] = rows[i]._withBonus(
          BonusShare(program: program, points: share, manual: false));
    }
  }
}

/// Smallest subset (up to [_maxRowsPerBonus] items) of [items] whose values
/// sum to [target] within 1 point.
List<int>? _subsetMatching(
    List<int> items, double Function(int) value, double target) {
  List<int>? search(int from, int left, double remaining) {
    if (remaining.abs() < 1) return const [];
    if (left == 0 || remaining < 0) return null;
    for (var k = from; k < items.length; k++) {
      final rest = search(k + 1, left - 1, remaining - value(items[k]));
      if (rest != null) return [items[k], ...rest];
    }
    return null;
  }

  // Trying sizes in increasing order makes the first hit the smallest set.
  for (var size = 1; size <= _maxRowsPerBonus; size++) {
    final found = search(0, size, target);
    if (found != null) return found;
  }
  return null;
}

/// The reward points a database transaction should hold according to the
/// statement.
class StatementRewardTarget {
  const StatementRewardTarget({
    required this.db,
    required this.target,
    required this.rows,
  });

  final StatementDbTransaction db;

  /// Sum of [ReconciliationRow.pdfRewards] (row points + placed bonus) over
  /// the statement rows paired with [db].
  final double target;

  /// The statement rows this transaction is paired with.
  final List<ReconciliationRow> rows;

  /// Paired by the loose amount rule, so the pairing itself may be wrong.
  bool get uncertain =>
      rows.any((r) => r.status == ReconciliationStatus.amountMismatch);

  double get change => target - db.rewards;
}

/// Database transactions whose reward points differ from the statement.
///
/// Rows covered by a bonus program total ([ReconciliationRow.program]) have
/// no per-transaction figure and are left out. While any of [bonusPrograms]
/// is neither placed on a row nor covering rows, rows without statement
/// points are left out too: their points may be in that program, so 0 is
/// not a trustworthy target.
List<StatementRewardTarget> statementRewardTargets(
  List<ReconciliationRow> rows, {
  List<StatementBonusProgram> bonusPrograms = const [],
}) {
  final accounted = {
    for (final row in rows) ...[
      for (final share in row.bonuses) share.program,
      if (row.program != null) row.program!,
    ],
  };
  final unplacedBonus =
      bonusPrograms.any((p) => p.points != 0 && !accounted.contains(p));
  final byDb = <String, List<ReconciliationRow>>{};
  for (final row in rows) {
    if (row.pdf == null || row.db == null) continue;
    byDb.putIfAbsent(row.db!.id, () => []).add(row);
  }
  final targets = <StatementRewardTarget>[];
  for (final group in byDb.values) {
    if (group.any((row) => row.program != null || !row.rewardsComparable)) {
      continue;
    }
    final rowPoints =
        group.fold<double>(0, (sum, row) => sum + row.pdfRewards!);
    if (unplacedBonus && rowPoints == 0) continue;
    // Linked charges keep their own points; the rest belongs to the base.
    final partsPoints = group.first.dbParts
        .fold<double>(0, (sum, t) => sum + t.rewards);
    final target = rowPoints - partsPoints;
    final db = group.first.db!;
    if ((target - db.rewards).abs() < 0.01) continue;
    targets.add(StatementRewardTarget(db: db, target: target, rows: group));
  }
  return targets;
}

import 'package:intl/intl.dart';

/// One credit card billing statement, derived from the card's bill
/// generation day (1-31). This is the single place that decides which
/// transactions belong to which statement; use it everywhere instead of
/// computing statement dates by hand.
///
/// Rule, for bill day B: the statement closing on B of month M is shown as
/// (B of M-1) + 1 day .. B of M, e.g. "29 Aug 2026 - 28 Sep 2026" for B = 28,
/// and it holds transactions dated from B of M-1 (inclusive) up to B of M
/// (exclusive): 28 Aug .. 27 Sep. A transaction on the bill day itself
/// (28 Sep) therefore goes into the next statement, so no transaction is
/// ever counted in two statements.
///
/// When B is past the end of a month (e.g. 31 in April), the month's last
/// day is used as that month's bill date.
class StatementPeriod {
  StatementPeriod._({
    required this.billDay,
    required this.closingMonth,
    required this.startInclusive,
    required this.endExclusive,
  });

  final int billDay;

  /// First day of the month in which this statement closes.
  final DateTime closingMonth;

  /// First transaction date included (previous month's bill date).
  final DateTime startInclusive;

  /// First transaction date NOT included (this statement's bill date).
  final DateTime endExclusive;

  /// The statement closing in [year]/[month].
  factory StatementPeriod.closingIn(int year, int month, int billDay) {
    final closing = DateTime(year, month);
    return StatementPeriod._(
      billDay: billDay,
      closingMonth: closing,
      startInclusive: billDate(closing.year, closing.month - 1, billDay),
      endExclusive: billDate(closing.year, closing.month, billDay),
    );
  }

  /// The statement that the transaction dated [date] belongs to.
  factory StatementPeriod.forDate(DateTime date, int billDay) {
    final day = DateTime(date.year, date.month, date.day);
    final thisMonthBill = billDate(day.year, day.month, billDay);
    return day.isBefore(thisMonthBill)
        ? StatementPeriod.closingIn(day.year, day.month, billDay)
        : StatementPeriod.closingIn(day.year, day.month + 1, billDay);
  }

  /// Bill date of [year]/[month], clamped to the month's last day.
  /// Month overflow is normalised (month 0 = December of the previous year).
  static DateTime billDate(int year, int month, int billDay) {
    final normalised = DateTime(year, month);
    final lastDay = DateTime(normalised.year, normalised.month + 1, 0).day;
    return DateTime(
      normalised.year,
      normalised.month,
      billDay > lastDay ? lastDay : billDay,
    );
  }

  /// Displayed start date ("29 Aug 2026").
  DateTime get displayStart => startInclusive.add(const Duration(days: 1));

  /// Displayed end date, the bill date ("28 Sep 2026").
  DateTime get displayEnd => endExclusive;

  StatementPeriod get previous =>
      StatementPeriod.closingIn(closingMonth.year, closingMonth.month - 1, billDay);

  StatementPeriod get next =>
      StatementPeriod.closingIn(closingMonth.year, closingMonth.month + 1, billDay);

  /// Whether a transaction dated [date] (time ignored) is in this statement.
  bool contains(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    return !day.isBefore(startInclusive) && day.isBefore(endExclusive);
  }

  /// Stable id, e.g. "2026-09-28".
  String get key => _sqlDate.format(endExclusive);

  /// "29 Aug 2026 - 28 Sep 2026".
  String get label =>
      '${_labelDate.format(displayStart)} - ${_labelDate.format(displayEnd)}';

  /// 'yyyy-MM-dd' bounds for SQL: DATE(x) >= start AND DATE(x) < end.
  String get sqlStartInclusive => _sqlDate.format(startInclusive);
  String get sqlEndExclusive => _sqlDate.format(endExclusive);

  static final _sqlDate = DateFormat('yyyy-MM-dd');
  static final _labelDate = DateFormat('dd MMM yyyy');

  @override
  bool operator ==(Object other) =>
      other is StatementPeriod &&
      other.billDay == billDay &&
      other.endExclusive == endExclusive;

  @override
  int get hashCode => Object.hash(billDay, endExclusive);

  @override
  String toString() => 'StatementPeriod($label)';
}

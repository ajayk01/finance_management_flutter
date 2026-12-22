
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

/// One transaction row read from a credit card statement PDF.
class StatementPdfTransaction {
  const StatementPdfTransaction({
    required this.date,
    required this.description,
    required this.amount,
    required this.isCredit,
    required this.rewards,
    this.time,
    this.isEmi = false,
    this.isInternational = false,
  });

  /// A cashback credit (e.g. "CASHBACK CREDIT NOV26-BASE 1%:23"): cards
  /// that pay rewards as money credit them as a transaction.
  bool get isCashback =>
      isCredit && description.toUpperCase().contains('CASHBACK');

  /// Transaction date (local, midnight).
  final DateTime date;

  /// `HH:mm` as printed on the statement, when present.
  final String? time;
  final String description;

  /// Always positive; see [isCredit] for the direction.
  final double amount;

  /// Payments, refunds and reversals (printed with a `+` before the amount).
  final bool isCredit;

  /// Reward points printed on the row (negative for reversals, 0 when blank).
  final double rewards;
  final bool isEmi;
  final bool isInternational;
}

/// One line of the statement's "Rewards Program Points Summary": bonus
/// points credited for the whole statement rather than on a transaction row
/// (e.g. "SmartBuy_Bonus_3X_RP_Promo 0000  150 pts").
class StatementBonusProgram {
  const StatementBonusProgram({required this.name, required this.points});

  final String name;
  final double points;

  /// Name with the bank's underscores turned into spaces.
  String get displayName => name.replaceAll('_', ' ');
}

/// The parts of a statement needed to reconcile it with the database.
class ParsedCardStatement {
  const ParsedCardStatement({
    required this.transactions,
    this.periodStart,
    this.periodEnd,
    this.bonusPrograms = const [],
    this.bonusTotal,
    this.hasRowRewards = true,
    this.cashbackCredited,
  });

  final List<StatementPdfTransaction> transactions;

  /// Rows of the "Rewards Program Points Summary" table (empty when the
  /// statement has none).
  final List<StatementBonusProgram> bonusPrograms;

  /// The table's printed "Total" row, when present.
  final double? bonusTotal;

  /// The transaction table has a REWARDS column. Without one (e.g. Axis
  /// Bank cashback cards) the statement says nothing about per-transaction
  /// points, so they must not be compared.
  final bool hasRowRewards;

  /// Cashback credited in this statement (the "Cashback Credited" figure,
  /// else the sum of cashback credit rows); null when there is none. Banks
  /// credit cashback for the previous cycle's spends.
  final double? cashbackCredited;

  double get transactionRewards =>
      transactions.fold<double>(0, (sum, t) => sum + t.rewards);

  double get bonusRewards =>
      bonusPrograms.fold<double>(0, (sum, p) => sum + p.points);

  /// Billing period printed on the statement, when it could be read.
  final DateTime? periodStart;
  final DateTime? periodEnd;
}

/// Thrown when the PDF is encrypted and the password is missing or wrong.
class StatementPasswordException implements Exception {
  const StatementPasswordException({required this.passwordWasGiven});
  final bool passwordWasGiven;

  @override
  String toString() => passwordWasGiven
      ? 'Incorrect statement password.'
      : 'This statement is password protected.';
}

/// Thrown when no transaction table could be found in the PDF.
class StatementFormatException implements Exception {
  const StatementFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// A positioned word from the PDF text layer.
@visibleForTesting
class StatementWord {
  const StatementWord({
    required this.text,
    required this.page,
    required this.left,
    required this.top,
  });

  final String text;
  final int page;
  final double left;
  final double top;
}

/// Parses credit card statement PDFs that print transactions in a table with
/// `DATE ... DESCRIPTION ... REWARDS ... AMOUNT` header columns (HDFC Bank
/// layout, e.g. Regalia Gold).
///
/// Words are placed into columns by the x position of the table header, and
/// into rows by their vertical distance from each row's date. This copes with
/// descriptions that wrap onto a second line, which line-based text
/// extraction splits apart.
class CreditCardStatementParser {
  CreditCardStatementParser._();

  /// Parses [bytes] off the UI thread.
  static Future<ParsedCardStatement> parse(
    Uint8List bytes, {
    String? password,
  }) =>
      compute(_parseInIsolate, (bytes, password));

  static ParsedCardStatement _parseInIsolate((Uint8List, String?) input) =>
      parseSync(input.$1, password: input.$2);

  static ParsedCardStatement parseSync(Uint8List bytes, {String? password}) {
    final PdfDocument document;
    try {
      document = password == null || password.isEmpty
          ? PdfDocument(inputBytes: bytes)
          : PdfDocument(inputBytes: bytes, password: password);
    } catch (error) {
      final message = error.toString().toLowerCase();
      if (message.contains('password') || message.contains('encrypt')) {
        throw StatementPasswordException(
            passwordWasGiven: password != null && password.isNotEmpty);
      }
      rethrow;
    }
    try {
      final words = <StatementWord>[];
      for (final line in PdfTextExtractor(document).extractTextLines()) {
        for (final word in line.wordCollection) {
          final text = _unescape(word.text).trim();
          if (text.isEmpty) continue;
          words.add(StatementWord(
            text: text,
            page: line.pageIndex,
            left: word.bounds.left,
            top: word.bounds.top,
          ));
        }
      }
      return parseWords(words);
    } finally {
      document.dispose();
    }
  }

  static final _dateWord = RegExp(r'^(\d{2})/(\d{2})/(\d{4})\|?$');

  /// "28OCT" (HSBC): no year, taken from the statement period.
  static final _dayMonthWord = RegExp(r'^(\d{2})([A-Za-z]{3})$');
  static const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL',
      'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

  /// Balance and total lines printed inside some transaction tables (HSBC
  /// dates its "NET OUTSTANDING BALANCE" line); they are not transactions.
  static final _summaryLine = RegExp(
      r'^(OPENING BALANCE|CLOSING BALANCE|PREVIOUS BALANCE|NET OUTSTANDING '
      r'BALANCE|TOTAL\b.*\b(OUTSTANDING|DUE|AMOUNT)|AVAILABLE CREDIT LIMIT)\b',
      caseSensitive: false);
  static final _timeWord = RegExp(r'^\d{2}:\d{2}$');
  static final _serialWord = RegExp(r'^\d{8,}$');
  static final _amount = RegExp(r'\d{1,3}(?:,\d{2,3})*(?:\.\d{1,2})|\d+\.\d{1,2}');
  static final _period = RegExp(
      r'(\d{1,2})\s+([A-Za-z]{3}),?\s+(\d{4})\s*(?:-|to)\s*(\d{1,2})\s+([A-Za-z]{3}),?\s+(\d{4})',
      caseSensitive: false);
  /// "October 29, 2026 to November 28, 2026" (ICICI).
  static final _monthFirstPeriod = RegExp(
      r'([A-Za-z]{3,9})\.?\s+(\d{1,2}),?\s+(\d{4})\s*(?:-|to)\s*([A-Za-z]{3,9})\.?\s+(\d{1,2}),?\s+(\d{4})',
      caseSensitive: false);
  static final _numericPeriod = RegExp(
      r'(\d{2})/(\d{2})/(\d{4})\s*-\s*(\d{2})/(\d{2})/(\d{4})');

  /// Row tolerance above a date line: wrapped descriptions start slightly
  /// higher than the date.
  static const _rowLead = 6.0;

  /// How far below its date a row can extend (a wrapped second line sits
  /// 4-7.5pt lower: HDFC ~5, ICICI ~7.3). Anything further down, such as
  /// HSBC's section and card-number lines 12pt+ below, is not part of the row.
  static const _rowDepth = 9.5;

  @visibleForTesting
  static ParsedCardStatement parseWords(List<StatementWord> words) {
    final pages = <int, List<StatementWord>>{};
    for (final word in words) {
      pages.putIfAbsent(word.page, () => []).add(word);
    }

    final lines = _textLines(words);
    final period = _findPeriod(lines);

    final transactions = <StatementPdfTransaction>[];
    var foundHeader = false;
    var hasRowRewards = false;
    final pageNumbers = pages.keys.toList()..sort();
    for (final page in pageNumbers) {
      final pageWords = pages[page]!;
      final headers = _findHeaders(pageWords);
      if (headers.isEmpty) continue;
      foundHeader = true;
      hasRowRewards |= headers.any((h) => h.rewardsLeft != null);
      transactions.addAll(_parsePage(pageWords, headers, period?.$2));
    }
    if (!foundHeader) {
      throw const StatementFormatException(
          'Could not find a transaction table (DATE / DESCRIPTION / REWARDS / '
          'AMOUNT) in this PDF.');
    }

    final bonus = _findBonusPrograms(lines);
    final programs = [...bonus.$1];
    // ICICI Amazon Pay reports earnings in an "EARNINGS" box, not per row.
    // Earnings beyond the rows' own points are treated as a bonus program,
    // so they can be linked to DB caps and are never compared as 0.
    final earned = _findEarned(lines);
    final rowPoints = transactions.fold<double>(0, (sum, t) => sum + t.rewards);
    if (earned != null && earned - rowPoints >= 1) {
      programs.add(StatementBonusProgram(
          name: 'Earnings (statement total)', points: earned - rowPoints));
    }
    return ParsedCardStatement(
      transactions: transactions,
      periodStart: period?.$1,
      periodEnd: period?.$2,
      bonusPrograms: programs,
      bonusTotal: bonus.$2,
      hasRowRewards: hasRowRewards,
      cashbackCredited: _findCashbackCredited(lines) ??
          (transactions.any((t) => t.isCashback)
              ? transactions
                  .where((t) => t.isCashback)
                  .fold<double>(0, (sum, t) => sum + t.amount)
              : null),
    );
  }

  /// The "Earned" figure of an earnings box: a line starting "Earned" and,
  /// within the next few lines, a row of numbers whose first is the earned
  /// amount (ICICI Amazon Pay: "Earned | Earnings transferred ..." / "0 0").
  static double? _findEarned(List<_TextLine> lines) {
    final values = RegExp(r'^([\d,]+(?:\.\d+)?)(?:\s+[\d,]+(?:\.\d+)?)*$');
    for (var i = 0; i < lines.length; i++) {
      if (!RegExp(r'^Earned\b').hasMatch(lines[i].text.trim())) continue;
      for (var j = i + 1; j < lines.length && j <= i + 4; j++) {
        final m = values.firstMatch(lines[j].text.trim());
        if (m != null) return double.parse(m.group(1)!.replaceAll(',', ''));
      }
    }
    return null;
  }

  /// "Cashback Credited" followed by the amount, on the same or next line.
  static double? _findCashbackCredited(List<_TextLine> lines) {
    final label = RegExp(r'cashback\s+credited\s*:?\s*([\d,]+\.\d{2})?$',
        caseSensitive: false);
    final amountOnly = RegExp(r'^(?:Rs\.?|₹)?\s*([\d,]+\.\d{2})$');
    for (var i = 0; i < lines.length; i++) {
      final match = label.firstMatch(lines[i].text.trim());
      if (match == null) continue;
      final inline = match.group(1);
      final next = i + 1 < lines.length
          ? amountOnly.firstMatch(lines[i + 1].text.trim())?.group(1)
          : null;
      final value = inline ?? next;
      if (value != null) return double.parse(value.replaceAll(',', ''));
    }
    return null;
  }

  /// Transaction table headers on a page: a row with DATE, a description
  /// heading and AMOUNT, plus optional REWARDS (HDFC), MERCHANT CATEGORY
  /// (Axis) and PI columns.
  static List<_Header> _findHeaders(List<StatementWord> pageWords) {
    final headers = <_Header>[];
    // Headings are matched case-insensitively ("Date", "Amount" on ICICI).
    for (final amount in pageWords.where((w) {
      final text = w.text.toUpperCase();
      return text == 'AMOUNT' || text == 'AMOUNTS';
    })) {
      bool sameRow(StatementWord w) => (w.top - amount.top).abs() < 3;
      final row = pageWords.where(sameRow).toList();
      // A heading row is short; prose that happens to mention "date" and
      // "amount" is not.
      if (row.length > 14) continue;
      StatementWord? find(String text) => row
          .where((w) => w.text.toUpperCase().replaceAll('.', '') == text)
          .firstOrNull;
      final date = find('DATE');
      final description = find('TRANSACTION') ??
          find('DESCRIPTION') ??
          find('DETAILS') ??
          find('PARTICULARS');
      if (date == null ||
          description == null ||
          !(date.left < description.left && description.left < amount.left)) {
        continue;
      }
      headers.add(_Header(
        top: amount.top,
        dateLeft: date.left,
        descriptionLeft: description.left,
        rewardsLeft: (find('REWARDS') ?? find('REWARD'))?.left,
        intlLeft: row
            .where((w) => w.text.toUpperCase().startsWith('INTL'))
            .firstOrNull
            ?.left,
        categoryLeft: find('MERCHANT')?.left ?? find('CATEGORY')?.left,
        amountLeft: amount.left,
        piLeft: find('PI')?.left,
        international: _sectionTitleAbove(pageWords, amount.top)
            .toLowerCase()
            .contains('international'),
      ));
    }
    headers.sort((a, b) => a.top.compareTo(b.top));
    return headers;
  }

  /// Text of the line just above a table header ("Domestic Transactions" /
  /// "International Transactions").
  static String _sectionTitleAbove(List<StatementWord> words, double top) {
    final above = words.where((w) => w.top < top - 3 && w.top > top - 30);
    if (above.isEmpty) return '';
    final nearest =
        above.map((w) => w.top).reduce((a, b) => a > b ? a : b);
    return above
        .where((w) => (w.top - nearest).abs() < 3)
        .map((w) => w.text)
        .join(' ');
  }

  /// The date in a date-column word, or null. A year-less "28OCT" takes the
  /// year that puts it on or before [periodEnd] (a statement spans < 1 year).
  static DateTime? _anchorDate(String text, DateTime? periodEnd) {
    final full = _dateWord.firstMatch(text);
    if (full != null) {
      return DateTime(int.parse(full.group(3)!), int.parse(full.group(2)!),
          int.parse(full.group(1)!));
    }
    final short = _dayMonthWord.firstMatch(text);
    if (short == null || periodEnd == null) return null;
    final month = _months.indexOf(short.group(2)!.toUpperCase()) + 1;
    if (month == 0) return null;
    final day = int.parse(short.group(1)!);
    final date = DateTime(periodEnd.year, month, day);
    return date.isAfter(periodEnd.add(const Duration(days: 31)))
        ? DateTime(periodEnd.year - 1, month, day)
        : date;
  }

  static List<StatementPdfTransaction> _parsePage(
      List<StatementWord> words, List<_Header> headers, DateTime? periodEnd) {
    _Header? headerFor(double top) =>
        headers.where((h) => h.top < top).lastOrNull;

    final anchors = <(StatementWord, _Header, DateTime)>[];
    for (final word in words) {
      final date = _anchorDate(word.text, periodEnd);
      if (date == null) continue;
      final header = headerFor(word.top);
      // Header labels may be centred over their column, so allow some slack.
      if (header == null || (word.left - header.dateLeft).abs() > 20) continue;
      anchors.add((word, header, date));
    }
    anchors.sort((a, b) => a.$1.top.compareTo(b.$1.top));

    final result = <StatementPdfTransaction>[];
    for (var i = 0; i < anchors.length; i++) {
      final (anchor, header, date) = anchors[i];
      final next = i + 1 < anchors.length ? anchors[i + 1] : null;
      // A row ends where the next row (of the same table) begins, and never
      // extends more than [_rowDepth] below its date.
      final limit = anchor.top + _rowDepth;
      final nextTop = next != null && identical(next.$2, header)
          ? next.$1.top - _rowLead
          : limit;
      final bottom = nextTop < limit ? nextTop : limit;
      final rowWords = words
          .where((w) =>
              !identical(w, anchor) &&
              w.top >= anchor.top - _rowLead &&
              w.top < bottom &&
              w.left >= header.dateLeft - 20 &&
              (header.piLeft == null || w.left < header.piLeft! - 5))
          .toList()
        ..sort((a, b) {
          final byLine = a.top - b.top;
          return byLine.abs() >= 2.5 ? byLine.sign.toInt() : a.left.compareTo(b.left);
        });
      final row = _buildRow(rowWords, header, date);
      if (row != null && !_summaryLine.hasMatch(row.description)) {
        result.add(row);
      }
    }
    return result;
  }

  static StatementPdfTransaction? _buildRow(
      List<StatementWord> words, _Header header, DateTime date) {
    final amountStart = header.amountLeft - 20;
    final rewardsStart =
        header.rewardsLeft == null ? null : header.rewardsLeft! - 15;
    final categoryStart =
        header.categoryLeft == null ? null : header.categoryLeft! - 20;
    // The foreign-currency amount column (ICICI "Intl.# amount") is skipped.
    final intlStart = header.intlLeft == null ? null : header.intlLeft! - 5;
    // The description runs up to the first column after it.
    final descriptionEnd = <double>[
      if (rewardsStart != null) rewardsStart,
      if (categoryStart != null) categoryStart,
      amountStart,
    ].reduce((a, b) => a < b ? a : b);

    String? time;
    var isEmi = false;
    final description = <String>[];
    final rewards = <String>[];
    final amount = <String>[];
    for (final word in words) {
      if (word.left < header.descriptionLeft - 3 &&
          _serialWord.hasMatch(word.text)) {
        // Reference / serial number column (ICICI "SerNo.").
        continue;
      }
      if (word.left < header.descriptionLeft - 3 &&
          (_timeWord.hasMatch(word.text) ||
              word.text == '|' ||
              word.text.toUpperCase() == 'EMI')) {
        // Date/time column, plus the "EMI" badge printed beside the time.
        // Other words left of a (possibly centred) description heading are
        // description.
        if (_timeWord.hasMatch(word.text)) time = word.text;
        if (word.text.toUpperCase() == 'EMI') isEmi = true;
      } else if (word.left < descriptionEnd) {
        description.add(word.text);
      } else if (rewardsStart != null &&
          word.left >= rewardsStart &&
          word.left < (intlStart ?? amountStart)) {
        rewards.add(word.text);
      } else if (word.left >= amountStart) {
        amount.add(word.text);
      }
      // Merchant category words are not needed.
    }

    final amountText = amount.join(' ');
    final amountMatch = _amount.firstMatch(amountText);
    if (amountMatch == null) return null;
    final value = double.parse(amountMatch.group(0)!.replaceAll(',', ''));

    final rewardsText = rewards.join('').replaceAll(',', '');
    final rewardsMatch = RegExp(r'([+-]?)(\d+(?:\.\d+)?)').firstMatch(rewardsText);
    var points = 0.0;
    if (rewardsMatch != null) {
      points = double.parse(rewardsMatch.group(2)!);
      if (rewardsMatch.group(1) == '-') points = -points;
    }

    return StatementPdfTransaction(
      date: date,
      time: time,
      description: description
          .join(' ')
          .replaceAll(RegExp(r'\*+\s*End of Statement\s*\*+', caseSensitive: false), '')
          .trim(),
      amount: value,
      isCredit: amountText.contains('+') || amountText.toUpperCase().contains('CR'),
      rewards: points,
      isEmi: isEmi,
      isInternational: header.international,
    );
  }

  /// Rebuilds reading-order text lines (words within 2pt vertically on the
  /// same page, sorted left to right), in page/top order.
  static List<_TextLine> _textLines(List<StatementWord> words) {
    final sorted = [...words]..sort((a, b) => a.page != b.page
        ? a.page.compareTo(b.page)
        : a.top.compareTo(b.top));
    final lines = <List<StatementWord>>[];
    for (final word in sorted) {
      final current = lines.isEmpty ? null : lines.last;
      if (current != null &&
          current.first.page == word.page &&
          (word.top - current.first.top).abs() <= 2) {
        current.add(word);
      } else {
        lines.add([word]);
      }
    }
    return [
      for (final line in lines)
        _TextLine(
          page: line.first.page,
          text: (line..sort((a, b) => a.left.compareTo(b.left)))
              .map((w) => w.text)
              .join(' '),
        ),
    ];
  }

  static (DateTime, DateTime)? _findPeriod(List<_TextLine> lines) {
    final format = DateFormat('d MMM yyyy', 'en_US');
    for (final line in lines) {
      final match = _period.firstMatch(line.text);
      if (match == null) continue;
      try {
        final start = format
            .parseLoose('${match.group(1)} ${match.group(2)} ${match.group(3)}');
        final end = format
            .parseLoose('${match.group(4)} ${match.group(5)} ${match.group(6)}');
        if (!end.isBefore(start)) return (start, end);
      } on FormatException {
        continue;
      }
    }
    for (final line in lines) {
      final m = _monthFirstPeriod.firstMatch(line.text);
      if (m == null) continue;
      DateTime? date(int i) {
        final month = _months.indexOf(
                m.group(i)!.substring(0, 3).toUpperCase()) +
            1;
        if (month == 0) return null;
        return DateTime(int.parse(m.group(i + 2)!), month,
            int.parse(m.group(i + 1)!));
      }
      final start = date(1);
      final end = date(4);
      if (start != null && end != null && !end.isBefore(start)) {
        return (start, end);
      }
    }
    // "03/11/2026 - 01/12/2026" (Axis Bank), day first.
    for (final line in lines) {
      final m = _numericPeriod.firstMatch(line.text);
      if (m == null) continue;
      DateTime date(int i) => DateTime(int.parse(m.group(i + 2)!),
          int.parse(m.group(i + 1)!), int.parse(m.group(i)!));
      final start = date(1);
      final end = date(4);
      if (!end.isBefore(start) && end.difference(start).inDays <= 45) {
        return (start, end);
      }
    }
    return null;
  }

  static final _bonusHeader = RegExp(r'PROGRAMS?\b.*\bBONUS\s+POINTS',
      caseSensitive: false);
  static final _bonusRow =
      RegExp(r'^(\d+)\s+(.+?)\s+(-?[\d,]+(?:\.\d+)?)\s*pts?$', caseSensitive: false);
  static final _bonusTotalRow =
      RegExp(r'^Total\s+(-?[\d,]+(?:\.\d+)?)\s*pts?$', caseSensitive: false);

  /// Reads the "Rewards Program Points Summary" table: numbered rows of
  /// `<SR> <PROGRAM> <POINTS> pts`, ending at the "Total" row.
  static (List<StatementBonusProgram>, double?) _findBonusPrograms(
      List<_TextLine> lines) {
    final programs = <StatementBonusProgram>[];
    double? total;
    for (var i = 0; i < lines.length; i++) {
      if (!_bonusHeader.hasMatch(lines[i].text)) continue;
      for (var j = i + 1; j < lines.length; j++) {
        final line = lines[j];
        if (line.page != lines[i].page) break;
        final totalMatch = _bonusTotalRow.firstMatch(line.text);
        if (totalMatch != null) {
          total = double.parse(totalMatch.group(1)!.replaceAll(',', ''));
          break;
        }
        final row = _bonusRow.firstMatch(line.text);
        if (row == null) break;
        programs.add(StatementBonusProgram(
          name: row.group(2)!.trim(),
          points: double.parse(row.group(3)!.replaceAll(',', '')),
        ));
      }
      break;
    }
    return (programs, total);
  }

  /// PDF text strings escape parentheses and backslashes.
  static String _unescape(String text) => text
      .replaceAll(r'\(', '(')
      .replaceAll(r'\)', ')')
      .replaceAll(r'\\', r'\');
}

class _Header {
  const _Header({
    required this.top,
    required this.dateLeft,
    required this.descriptionLeft,
    required this.rewardsLeft,
    required this.categoryLeft,
    this.intlLeft,
    required this.amountLeft,
    required this.piLeft,
    required this.international,
  });

  final double top;
  final double dateLeft;
  final double descriptionLeft;
  final double? rewardsLeft;
  final double? categoryLeft;
  final double? intlLeft;
  final double amountLeft;
  final double? piLeft;
  final bool international;
}

class _TextLine {
  const _TextLine({required this.page, required this.text});
  final int page;
  final String text;
}

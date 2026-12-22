import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import '../services/credit_card_statement_parser.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../utils/statement_reconciliation.dart';

typedef LoadStatementDbTransactions = Future<List<StatementDbTransaction>>
    Function(String cardId, {required DateTime start, required DateTime end});

/// Upload a credit card statement PDF and compare each of its transactions
/// with the transactions recorded for the card in the database.
class CreditCardStatementScreen extends StatefulWidget {
  const CreditCardStatementScreen({
    super.key,
    required this.card,
    this.loadDbTransactions =
        DirectSqlService.getCreditCardStatementTransactions,
  });

  final CreditCardAccount card;
  final LoadStatementDbTransactions loadDbTransactions;

  @override
  State<CreditCardStatementScreen> createState() =>
      _CreditCardStatementScreenState();
}

enum _Filter { all, issues }

class _CreditCardStatementScreenState extends State<CreditCardStatementScreen> {
  /// DB rows are fetched this many days beyond the statement period so that
  /// transactions recorded a day or two off still pair up.
  static const _fetchPadding = Duration(days: 3);

  String? _fileName;
  ParsedCardStatement? _statement;
  DateTime? _periodStart;
  DateTime? _periodEnd;
  List<StatementDbTransaction> _dbRows = [];

  /// DB transactions of the cycle before the statement, whose points the
  /// statement's cashback pays out (null until loaded / when not needed).
  List<StatementDbTransaction>? _previousCycleDb;
  List<ReconciliationRow> _rows = [];

  /// Bonus programs the user placed on a statement row by hand.
  Map<StatementBonusProgram, StatementPdfTransaction> _assignedBonus = {};

  /// Bonus programs linked to DB caps (program covers every transaction
  /// under them). Saved per card by program name.
  Map<StatementBonusProgram, Set<int>> _programCaps = {};

  /// Programs in [_programCaps] linked by a name match, not by the user.
  Set<StatementBonusProgram> _suggestedLinks = {};
  List<({int id, String name, bool isBase})> _capOptions = [];

  String get _programCapsKey => 'statement_program_caps_${widget.card.id}';
  String? _status; // progress text while busy
  String? _error;
  _Filter _filter = _Filter.all;

  bool get _busy => _status != null;

  Future<void> _pickStatement() async {
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        dialogTitle: 'Select credit card statement',
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
    } catch (error) {
      setState(() => _error = 'Unable to open the file picker: $error');
      return;
    }
    if (file == null || !mounted) return;
    setState(() {
      _status = 'Reading ${file!.name}...';
      _error = null;
    });
    try {
      final bytes = await file.readAsBytes();
      final statement = await _parseWithPassword(bytes);
      if (statement == null) {
        if (mounted) setState(() => _status = null);
        return;
      }
      if (statement.transactions.isEmpty) {
        throw const StatementFormatException(
            'No transactions were found in this statement.');
      }
      final dates = statement.transactions.map((t) => t.date).toList()..sort();
      _fileName = file.name;
      _statement = statement;
      _periodStart = statement.periodStart ?? dates.first;
      _periodEnd = statement.periodEnd ?? dates.last;
      _filter = _Filter.all;
      _assignedBonus = {};
      _programCaps = {};
      _suggestedLinks = {};
      _previousCycleDb = null;
      await _loadDb();
    } catch (error) {
      debugPrint('[CardStatement] Unable to read statement: $error');
      if (!mounted) return;
      setState(() {
        _status = null;
        _error = error is StatementFormatException
            ? error.message
            : 'Unable to read this statement: $error';
      });
    }
  }

  /// Parses [bytes], asking for the password while the PDF stays locked.
  /// Returns null when the user cancels the password prompt.
  Future<ParsedCardStatement?> _parseWithPassword(Uint8List data) async {
    String? password;
    while (true) {
      try {
        return await CreditCardStatementParser.parse(data, password: password);
      } on StatementPasswordException catch (error) {
        if (!mounted) return null;
        password = await _askPassword(retry: error.passwordWasGiven);
        if (password == null) return null;
      }
    }
  }

  Future<String?> _askPassword({required bool retry}) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Statement password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              retry
                  ? 'That password did not work. Try again.'
                  : 'This PDF is password protected.',
              style: TextStyle(
                  fontSize: 13,
                  color: retry ? Colors.red.shade700 : Colors.grey.shade700),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (value) => Navigator.pop(context, value),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Open')),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _loadDb() async {
    final statement = _statement;
    final start = _periodStart;
    final end = _periodEnd;
    if (statement == null || start == null || end == null) return;
    setState(() {
      _status = 'Fetching transactions from the database...';
      _error = null;
    });
    try {
      final dbRows = await widget.loadDbTransactions(
        widget.card.id,
        start: start.subtract(_fetchPadding),
        end: end.add(_fetchPadding),
      );
      if (statement.bonusPrograms.isNotEmpty && _capOptions.isEmpty) {
        _capOptions = await _loadCapOptions();
      }
      final saved = await _loadProgramCaps(statement.bonusPrograms);
      List<StatementDbTransaction>? previous;
      if (statement.cashbackCredited != null) {
        final cycle = _previousCycle;
        previous = await widget.loadDbTransactions(widget.card.id,
            start: cycle.start, end: cycle.end);
      }
      if (!mounted) return;
      setState(() {
        _dbRows = dbRows;
        _previousCycleDb = previous;
        _programCaps = {..._programCaps, ...saved};
        _reconcile();
        _suggestProgramLinks();
        _status = null;
      });
    } catch (error) {
      debugPrint('[CardStatement] Unable to load DB transactions: $error');
      if (!mounted) return;
      setState(() {
        _dbRows = [];
        _rows = [];
        _status = null;
        _error = 'Unable to load transactions from the database.';
      });
    }
  }

  void _reconcile() {
    final statement = _statement!;
    _rows = reconcileStatement(
      pdfRows: statement.transactions,
      dbRows: _dbRows,
      periodStart: _periodStart!,
      periodEnd: _periodEnd!,
      bonusPrograms: statement.bonusPrograms,
      assignedBonus: _assignedBonus,
      programCaps: _programCaps,
      compareRowRewards: statement.hasRowRewards,
    );
  }

  /// The billing cycle before the one shown: same days, one month earlier,
  /// ending the day before this cycle starts.
  DateTimeRange get _previousCycle {
    final start = _periodStart!;
    return DateTimeRange(
      start: DateTime(start.year, start.month - 1, start.day),
      end: start.subtract(const Duration(days: 1)),
    );
  }

  /// Cashback credited on the statement next to the DB points of the
  /// previous cycle's spends (cashback is paid one cycle late).
  Widget _buildCashback() {
    final credited = _statement!.cashbackCredited!;
    final previous = _previousCycleDb ?? const <StatementDbTransaction>[];
    final earning = previous.where((t) => t.rewards != 0).toList();
    final dbPoints = earning.fold<double>(0, (sum, t) => sum + t.rewards);
    final differs = (dbPoints - credited).abs() >= 1;
    final cycle = _previousCycle;
    final format = DateFormat('dd MMM');
    final cashbackRows = _rows.where((r) => r.pdf?.isCashback ?? false);
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Cashback',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B))),
          const SizedBox(height: 2),
          Text(
            'This card pays rewards as cashback, credited one cycle late. '
            'The cashback on this statement is compared with the DB points '
            'of the previous cycle (${format.format(cycle.start)} - '
            '${format.format(cycle.end)}).',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 8),
          _SummaryLine(
            label: 'Cashback credited',
            pdf: formatINR(credited),
            db: '',
            compare: false,
          ),
          _SummaryLine(
            label: 'DB points, previous cycle (${earning.length} txns)',
            pdf: '',
            db: _points(dbPoints),
            compare: false,
          ),
          Text(
            differs
                ? 'Differs by ${_points(credited - dbPoints)}'
                : 'Matches the DB points',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: differs
                    ? const Color(0xFFDC2626)
                    : const Color(0xFF16A34A)),
          ),
          if (cashbackRows.any((r) => r.db == null))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'The cashback credit itself is not recorded in the DB yet.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            ),
        ],
      ),
    );
  }

  Future<List<({int id, String name, bool isBase})>> _loadCapOptions() async {
    try {
      return await DirectSqlService.getCreditCardCapOptions(widget.card.id);
    } catch (error) {
      debugPrint('[CardStatement] Unable to load caps: $error');
      return const [];
    }
  }

  /// Saved program -> cap links for this card, for the programs present.
  Future<Map<StatementBonusProgram, Set<int>>> _loadProgramCaps(
      List<StatementBonusProgram> programs) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_programCapsKey);
      if (raw == null) return const {};
      final saved = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      return {
        for (final program in programs)
          if (saved[program.name] is List)
            program: {
              for (final id in saved[program.name] as List)
                if (id is int) id,
            },
      };
    } catch (error) {
      debugPrint('[CardStatement] Unable to read program links: $error');
      return const {};
    }
  }

  Future<void> _saveProgramCaps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_programCapsKey);
      final saved = raw == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      for (final program in _statement!.bonusPrograms) {
        if (_suggestedLinks.contains(program)) continue;
        final caps = _programCaps[program];
        if (caps == null || caps.isEmpty) {
          saved.remove(program.name);
        } else {
          saved[program.name] = caps.toList()..sort();
        }
      }
      await prefs.setString(_programCapsKey, jsonEncode(saved));
    } catch (error) {
      debugPrint('[CardStatement] Unable to save program links: $error');
    }
  }

  /// Links each program that is still unplaced to a DB cap sharing a
  /// distinctive word with it ("Rewards on Phonepe UPI" -> "PhonePe
  /// Spends"). Shown as suggested until the user confirms or changes it.
  void _suggestProgramLinks() {
    const generic = {'rewards', 'reward', 'points', 'point', 'spends', 'spend',
        'bonus', 'cashback', 'program', 'on', 'and', 'the', 'for'};
    Set<String> words(String text) => {
          for (final w in text.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
            if (w.length >= 4 && !generic.contains(w)) w,
        };
    final placed = {
      for (final row in _rows) ...[
        for (final share in row.bonuses) share.program,
        if (row.program != null) row.program!,
      ],
    };
    var changed = false;
    for (final program in _statement!.bonusPrograms) {
      if (placed.contains(program) ||
          _programCaps.containsKey(program) ||
          _assignedBonus.containsKey(program)) {
        continue;
      }
      final programWords = words(program.name);
      final matches = _capOptions
          .where((c) => words(c.name).any(programWords.contains))
          .toList();
      if (matches.length != 1) continue;
      _programCaps = {..._programCaps, program: {matches.single.id}};
      _suggestedLinks = {..._suggestedLinks, program};
      changed = true;
    }
    if (changed) _reconcile();
  }

  /// Lets the user choose the statement row a bonus program belongs to.
  Future<void> _assignBonus(StatementBonusProgram program) async {
    if (_capOptions.isEmpty) _capOptions = await _loadCapOptions();
    if (!mounted) return;
    final choice = await showDialog<_BonusChoice>(
      context: context,
      builder: (_) => _AssignBonusDialog(
        program: program,
        transactions: _statement!.transactions,
        caps: _capOptions,
        currentTransaction: _assignedBonus[program],
        currentCaps: _programCaps[program] ?? const {},
      ),
    );
    if (choice == null || !mounted) return;
    setState(() {
      _assignedBonus = {..._assignedBonus}..remove(program);
      _programCaps = {..._programCaps}..remove(program);
      _suggestedLinks = {..._suggestedLinks}..remove(program);
      if (choice.transaction != null) {
        _assignedBonus[program] = choice.transaction!;
      }
      if (choice.capIds.isNotEmpty) _programCaps[program] = choice.capIds;
      _reconcile();
    });
    await _saveProgramCaps();
  }

  Future<void> _editRewards(ReconciliationRow row) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EditRewardsDialog(card: widget.card, row: row),
    );
    if (saved != true || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Rewards updated.')));
    await _loadDb();
  }

  Future<void> _changePeriod() async {
    final start = _periodStart;
    final end = _periodEnd;
    if (start == null || end == null) return;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: DateTimeRange(start: start, end: end),
      helpText: 'Database date range',
    );
    if (picked == null || !mounted) return;
    _periodStart = picked.start;
    _periodEnd = picked.end;
    await _loadDb();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF1E293B),
        elevation: 0,
        centerTitle: true,
        title: Text('${widget.card.name} - Statement',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          if (_statement != null && !_busy)
            IconButton(
              tooltip: 'Upload another statement',
              icon: const Icon(Icons.upload_file_rounded),
              onPressed: _pickStatement,
            ),
        ],
      ),
      body: _busy
          ? Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_status!, style: TextStyle(color: Colors.grey.shade600)),
            ]))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null) _ErrorBanner(message: _error!),
                if (_statement == null)
                  _UploadCard(onPick: _pickStatement)
                else ...[
                  _buildPeriodCard(),
                  const SizedBox(height: 12),
                  _buildSummary(),
                  const SizedBox(height: 12),
                  if (_statement!.bonusPrograms.isNotEmpty) ...[
                    _buildBonusPrograms(),
                    const SizedBox(height: 12),
                  ],
                  if (_statement!.cashbackCredited != null) ...[
                    _buildCashback(),
                    const SizedBox(height: 12),
                  ],
                  _buildApplyRewards(),
                  _buildFilterBar(),
                  const SizedBox(height: 8),
                  _buildTable(),
                ],
              ],
            ),
    );
  }

  Widget _buildPeriodCard() {
    final format = DateFormat('dd MMM yyyy');
    final fromPdf = _statement!.periodStart != null &&
        _periodStart == _statement!.periodStart &&
        _periodEnd == _statement!.periodEnd;
    return _Card(
      child: Row(children: [
        const Icon(Icons.picture_as_pdf_rounded, color: Color(0xFFDC2626)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_fileName ?? 'Statement',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, color: Color(0xFF1E293B))),
              const SizedBox(height: 2),
              Text(
                '${format.format(_periodStart!)} - ${format.format(_periodEnd!)}'
                '${fromPdf ? '  (billing period)' : ''}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ],
          ),
        ),
        TextButton(onPressed: _changePeriod, child: const Text('Change')),
      ]),
    );
  }

  Widget _buildSummary() {
    double sum(Iterable<double> values) =>
        values.fold<double>(0, (total, v) => total + v);
    final pdf = _statement!.transactions;
    // A combined DB entry appears on several rows; count it once.
    final db = {
      for (final row in _rows)
        for (final t in row.dbAll) t.id: t,
    }.values;
    final counts = <ReconciliationStatus, int>{};
    for (final row in _rows) {
      counts[row.status] = (counts[row.status] ?? 0) + 1;
    }
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SummaryHeader(),
          _SummaryLine(
            label: 'Spends',
            pdf: formatINR(sum(pdf.where((t) => !t.isCredit).map((t) => t.amount))),
            db: formatINR(sum(db.where((t) => !t.isCredit).map((t) => t.amount))),
          ),
          _SummaryLine(
            label: 'Payments / credits',
            pdf: formatINR(sum(pdf.where((t) => t.isCredit).map((t) => t.amount))),
            db: formatINR(sum(db.where((t) => t.isCredit).map((t) => t.amount))),
          ),
          if (!_statement!.hasRowRewards)
            _SummaryLine(
              label: 'Reward points',
              pdf: 'Not listed',
              db: _points(sum(db.map((t) => t.rewards))),
              compare: false,
            )
          else if (_statement!.bonusPrograms.isEmpty)
            _SummaryLine(
              label: 'Reward points',
              pdf: _points(_statement!.transactionRewards),
              db: _points(sum(db.map((t) => t.rewards))),
            )
          else ...[
            // The DB keeps bonus points on the transaction, so only the
            // statement's row points + bonus total compares with it.
            _SummaryLine(
              label: 'Points on transactions',
              pdf: _points(_statement!.transactionRewards),
              db: '',
              compare: false,
            ),
            _SummaryLine(
              label: 'Bonus program points',
              pdf: _points(_statement!.bonusRewards),
              db: '',
              compare: false,
            ),
            _SummaryLine(
              label: 'Total reward points',
              pdf: _points(_statement!.transactionRewards +
                  _statement!.bonusRewards),
              db: _points(sum(db.map((t) => t.rewards))),
              bold: true,
            ),
          ],
          _SummaryLine(
            label: 'Transactions',
            pdf: '${pdf.length}',
            db: '${db.length}',
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final status in ReconciliationStatus.values)
              if ((counts[status] ?? 0) > 0)
                _StatusChip(status: status, count: counts[status]!),
          ]),
        ],
      ),
    );
  }

  /// The statement's "Rewards Program Points Summary", with the
  /// transaction(s) each bonus was traced to in the database.
  Widget _buildBonusPrograms() {
    final statement = _statement!;
    final printedTotal = statement.bonusTotal;
    final totalMismatch = printedTotal != null &&
        (printedTotal - statement.bonusRewards).abs() >= 1;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Rewards program points',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B))),
          const SizedBox(height: 2),
          Text(
            'Bonus points the bank lists separately. A bonus for one '
            'transaction is added to that row\'s statement points (found '
            'where the DB points exceed the row by that amount, or assigned '
            'by you). A program covering many transactions is linked to DB '
            'caps and compared as a total.',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 8),
          for (final program in statement.bonusPrograms)
            _BonusProgramLine(
              program: program,
              rows: _rows
                  .where((r) =>
                      r.bonuses.any((b) => identical(b.program, program)))
                  .toList(),
              manual: _assignedBonus.containsKey(program),
              groupRows: _rows
                  .where((r) => identical(r.program, program))
                  .toList(),
              capNames: [
                for (final cap in _capOptions)
                  if (_programCaps[program]?.contains(cap.id) ?? false)
                    cap.name,
              ],
              suggested: _suggestedLinks.contains(program),
              onAssign: () => _assignBonus(program),
            ),
          const Divider(height: 16),
          Row(children: [
            const Expanded(
                child: Text('Total',
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700))),
            Text('${_points(statement.bonusRewards)} pts',
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF7C3AED))),
          ]),
          if (totalMismatch)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Statement prints a total of ${_points(printedTotal)} pts; '
                'some program rows may not have been read.',
                style: const TextStyle(fontSize: 11, color: Color(0xFFDC2626)),
              ),
            ),
        ],
      ),
    );
  }

  /// "Apply statement rewards" action, shown while DB points differ.
  Widget _buildApplyRewards() {
    final targets = statementRewardTargets(_rows,
        bonusPrograms: _statement!.bonusPrograms);
    if (targets.isEmpty) return const SizedBox();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _Card(
        child: Row(children: [
          const Icon(Icons.auto_fix_high_rounded, color: Color(0xFF7C3AED)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${targets.length} DB transaction${targets.length == 1 ? '' : 's'} '
              'hold different reward points from the statement.',
              style: const TextStyle(fontSize: 13, color: Color(0xFF1E293B)),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: () => _applyStatementRewards(targets),
            child: const Text('Apply'),
          ),
        ]),
      ),
    );
  }

  Future<void> _applyStatementRewards(
      List<StatementRewardTarget> targets) async {
    final traced = {
      for (final row in _rows) ...[
        for (final share in row.bonuses) share.program,
        if (row.program != null) row.program!,
      ],
    };
    final updated = await showDialog<int>(
      context: context,
      builder: (_) => _ApplyRewardsDialog(
        card: widget.card,
        targets: targets,
        untracedBonus: _statement!.bonusPrograms
            .where((p) => !traced.contains(p))
            .toList(),
      ),
    );
    if (updated == null || updated == 0 || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Updated rewards on $updated transaction${updated == 1 ? '' : 's'}.')));
    await _loadDb();
  }

  Widget _buildFilterBar() {
    final issues = _rows.where((r) => r.status.isIssue).length;
    return Row(children: [
      const Text('Transactions',
          style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1E293B))),
      const Spacer(),
      SegmentedButton<_Filter>(
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        segments: [
          ButtonSegment(value: _Filter.all, label: Text('All ${_rows.length}')),
          ButtonSegment(value: _Filter.issues, label: Text('Issues $issues')),
        ],
        selected: {_filter},
        onSelectionChanged: (value) => setState(() => _filter = value.first),
      ),
    ]);
  }

  Widget _buildTable() {
    final rows = _filter == _Filter.all
        ? _rows
        : _rows.where((r) => r.status.isIssue).toList();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(children: [
        const _TableHeader(),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
                _filter == _Filter.issues
                    ? 'Every statement row matches the database.'
                    : 'No transactions.',
                style: TextStyle(color: Colors.grey.shade600)),
          ),
        for (final row in rows)
          _ReconciliationTile(
            row: row,
            onEditRewards: row.db == null ? null : () => _editRewards(row),
          ),
      ]),
    );
  }
}

String _points(double value) {
  final text = value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);
  return value > 0 ? '+$text' : text;
}

Color _statusColor(ReconciliationStatus status) => switch (status) {
      ReconciliationStatus.matched => const Color(0xFF16A34A),
      ReconciliationStatus.combined => const Color(0xFF0D9488),
      ReconciliationStatus.split => const Color(0xFF0D9488),
      ReconciliationStatus.inProgram => const Color(0xFF0891B2),
      ReconciliationStatus.rewardsMismatch => const Color(0xFF7C3AED),
      ReconciliationStatus.amountMismatch => const Color(0xFFEA580C),
      ReconciliationStatus.onlyInPdf => const Color(0xFFDC2626),
      ReconciliationStatus.onlyInDb => const Color(0xFF2563EB),
    };

// Column widths shared by the table header and rows.
const _sourceWidth = 34.0;
const _dateWidth = 46.0;
const _amountWidth = 80.0;
const _rewardsWidth = 44.0;

class _TableHeader extends StatelessWidget {
  const _TableHeader();

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
        fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF475569));
    return Container(
      color: const Color(0xFFF1F5F9),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: const Row(children: [
        SizedBox(width: _sourceWidth),
        SizedBox(width: _dateWidth, child: Text('Date', style: style)),
        Expanded(child: Text('Description', style: style)),
        SizedBox(
            width: _amountWidth,
            child: Text('Amount', style: style, textAlign: TextAlign.right)),
        SizedBox(
            width: _rewardsWidth,
            child: Text('Rewards', style: style, textAlign: TextAlign.right)),
      ]),
    );
  }
}

class _ReconciliationTile extends StatelessWidget {
  const _ReconciliationTile({required this.row, this.onEditRewards});
  final ReconciliationRow row;
  final VoidCallback? onEditRewards;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(row.status);
    final pdf = row.pdf;
    final db = row.db;
    return Container(
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: color, width: 4),
          bottom: BorderSide(color: Colors.grey.shade200),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SourceLine(
            source: 'PDF',
            sourceColor: const Color(0xFFDC2626),
            date: pdf?.date,
            description: pdf == null
                ? null
                : [
                    if (pdf.isEmi) 'EMI',
                    if (pdf.isInternational) 'Intl',
                    pdf.description,
                  ].join(' · '),
            amount: pdf?.amount,
            isCredit: pdf?.isCredit ?? false,
            rewards: row.pdfRewards,
            bonus: row.bonusPoints,
            highlightAmount: row.amountDiffers,
            highlightRewards: row.rewardsDiffer,
          ),
          const SizedBox(height: 6),
          _SourceLine(
            source: 'DB',
            sourceColor: const Color(0xFF7C3AED),
            date: db?.date,
            description: db == null
                ? null
                : [
                    db.description,
                    if (db.category != null &&
                        db.category!.isNotEmpty &&
                        db.category != db.description)
                      db.category!,
                  ].join(' · '),
            amount: db?.amount,
            isCredit: db?.isCredit ?? false,
            rewards: db?.rewards,
            highlightAmount: row.amountDiffers,
            highlightRewards: row.rewardsDiffer,
          ),
          for (final part in row.dbParts) ...[
            const SizedBox(height: 4),
            _SourceLine(
              source: '+DB',
              sourceColor: const Color(0xFF7C3AED),
              date: part.date,
              description: part.description,
              amount: part.amount,
              isCredit: part.isCredit,
              rewards: part.rewards,
              highlightAmount: false,
              highlightRewards: false,
            ),
          ],
          if (row.status != ReconciliationStatus.matched ||
              (db != null && onEditRewards != null))
            Padding(
              padding: const EdgeInsets.only(left: _sourceWidth, top: 2),
              child: Row(children: [
                Expanded(child: _statusText(color)),
                if (db != null && onEditRewards != null)
                  TextButton.icon(
                    onPressed: onEditRewards,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 14),
                    label: const Text('Edit rewards'),
                  ),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _statusText(Color color) {
    final bonusNote = row.bonuses.isEmpty
        ? null
        : 'Includes ${row.bonuses.map((b) => '${_points(b.points)} ${b.program.displayName}').join(', ')}';
    if (row.status == ReconciliationStatus.matched) {
      return bonusNote == null
          ? const SizedBox()
          : Text(bonusNote,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF0891B2)));
    }
    return Text(
                row.status == ReconciliationStatus.amountMismatch
                    ? '${row.status.label} by ${formatINR((row.pdf!.amount - row.dbAmount).abs())}'
                    : row.status == ReconciliationStatus.rewardsMismatch
                        ? '${row.status.label} by ${_points(-row.rewardsGap)} pts${bonusNote == null ? '' : ' · $bonusNote'}'
                        : row.status == ReconciliationStatus.combined
                            ? 'One DB entry of ${formatINR(row.db!.amount)} covers ${row.combinedCount} statement rows'
                            : row.status == ReconciliationStatus.split
                                ? 'DB: ${formatINR(row.db!.amount)} + charges ${formatINR(row.dbAmount - row.db!.amount)}'
                            : row.status == ReconciliationStatus.inProgram
                                ? 'Points counted in ${row.program!.displayName}'
                            : [row.status.label, if (bonusNote != null) bonusNote].join(' · '),
                style: TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w600, color: color),
    );
  }
}

class _SourceLine extends StatelessWidget {
  const _SourceLine({
    required this.source,
    required this.sourceColor,
    required this.date,
    required this.description,
    required this.amount,
    required this.isCredit,
    required this.rewards,
    this.bonus = 0,
    required this.highlightAmount,
    required this.highlightRewards,
  });

  final String source;
  final Color sourceColor;
  final DateTime? date;
  final String? description;
  final double? amount;
  final bool isCredit;
  final double? rewards;

  /// Bonus program points included in [rewards].
  final double bonus;
  final bool highlightAmount;
  final bool highlightRewards;

  static const _text = TextStyle(fontSize: 12, color: Color(0xFF1E293B));
  static const _diff = Color(0xFFDC2626);

  @override
  Widget build(BuildContext context) {
    final tag = SizedBox(
      width: _sourceWidth,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: sourceColor.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(source,
              style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: sourceColor)),
        ),
      ),
    );
    if (description == null) {
      return Row(children: [
        tag,
        Text('Not found',
            style: TextStyle(
                fontSize: 12,
                fontStyle: FontStyle.italic,
                color: Colors.grey.shade500)),
      ]);
    }
    final amountColor = highlightAmount
        ? _diff
        : isCredit
            ? const Color(0xFF16A34A)
            : const Color(0xFF1E293B);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tag,
        SizedBox(
          width: _dateWidth,
          child: Text(DateFormat('dd MMM').format(date!), style: _text),
        ),
        Expanded(
          child: Text(description!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: _text.copyWith(height: 1.25)),
        ),
        SizedBox(
          width: _amountWidth,
          child: Text(
            '${isCredit ? '+' : ''}${formatINR(amount!)}',
            textAlign: TextAlign.right,
            style: _text.copyWith(
                color: amountColor,
                fontWeight:
                    highlightAmount ? FontWeight.w700 : FontWeight.w600),
          ),
        ),
        SizedBox(
          width: _rewardsWidth,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                rewards == 0 ? '-' : _points(rewards!),
                textAlign: TextAlign.right,
                style: _text.copyWith(
                    color: highlightRewards ? _diff : const Color(0xFF7C3AED),
                    fontWeight:
                        highlightRewards ? FontWeight.w700 : FontWeight.w500),
              ),
              if (bonus != 0)
                Text(
                  '${_points(rewards! - bonus).replaceFirst('+', '')}${_points(bonus)}',
                  textAlign: TextAlign.right,
                  style:
                      const TextStyle(fontSize: 9, color: Color(0xFF0891B2)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SummaryHeader extends StatelessWidget {
  const _SummaryHeader();

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
        fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF64748B));
    return const Padding(
      padding: EdgeInsets.only(bottom: 6),
      child: Row(children: [
        Expanded(child: Text('Summary', style: style)),
        SizedBox(
            width: 96,
            child: Text('PDF', style: style, textAlign: TextAlign.right)),
        SizedBox(
            width: 96,
            child: Text('DB', style: style, textAlign: TextAlign.right)),
      ]),
    );
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({
    required this.label,
    required this.pdf,
    required this.db,
    this.compare = true,
    this.bold = false,
  });
  final String label;
  final String pdf;
  final String db;

  /// Highlight in red when [pdf] and [db] differ.
  final bool compare;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final differs = compare && pdf != db;
    final valueStyle = TextStyle(
        fontSize: 13,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
        color: differs ? const Color(0xFFDC2626) : const Color(0xFF1E293B));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(
            child: Text(label,
                style:
                    const TextStyle(fontSize: 13, color: Color(0xFF475569)))),
        SizedBox(
            width: 96,
            child: Text(pdf, style: valueStyle, textAlign: TextAlign.right)),
        SizedBox(
            width: 96,
            child: Text(db, style: valueStyle, textAlign: TextAlign.right)),
      ]),
    );
  }
}

class _BonusProgramLine extends StatelessWidget {
  const _BonusProgramLine({
    required this.program,
    required this.rows,
    required this.manual,
    required this.groupRows,
    required this.capNames,
    required this.suggested,
    required this.onAssign,
  });
  final StatementBonusProgram program;

  /// Rows covered through a DB cap link (see [capNames]).
  final List<ReconciliationRow> groupRows;
  final List<String> capNames;

  /// The cap link came from a name match, not the user.
  final bool suggested;

  /// Rows this program was placed on; empty when it fits none.
  final List<ReconciliationRow> rows;

  /// Placed by the user rather than found automatically.
  final bool manual;
  final VoidCallback onAssign;

  @override
  Widget build(BuildContext context) {
    final linked = rows
        .map((r) =>
            '${r.pdf!.description} (${DateFormat('dd MMM').format(r.date)})')
        .join(', ');
    final linkedToCaps = capNames.isNotEmpty;
    final dbPoints =
        groupRows.fold<double>(0, (sum, r) => sum + r.dbRewards);
    final groupDiffers = linkedToCaps && (dbPoints - program.points).abs() >= 1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(program.displayName,
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1E293B))),
                const SizedBox(height: 2),
                if (linkedToCaps) ...[
                  Text(
                    'Covers ${groupRows.length} transactions under '
                    '${capNames.join(', ')}${suggested ? ' (suggested)' : ''}',
                    style:
                        const TextStyle(fontSize: 11, color: Color(0xFF0891B2)),
                  ),
                  Text(
                    'DB ${_points(dbPoints)} pts'
                    '${groupDiffers ? ' · differs by ${_points(dbPoints - program.points)}' : ' · matches'}',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: groupDiffers
                            ? const Color(0xFFDC2626)
                            : const Color(0xFF16A34A)),
                  ),
                ] else
                  Text(
                    rows.isEmpty
                        ? 'Not placed on a transaction'
                        : '${manual ? 'Assigned to' : 'Added to'} $linked',
                    style: TextStyle(
                        fontSize: 11,
                        color: rows.isEmpty
                            ? Colors.grey.shade500
                            : const Color(0xFF0891B2)),
                  ),
                const SizedBox(height: 2),
                InkWell(
                  onTap: onAssign,
                  child: Text(
                      rows.isEmpty && !linkedToCaps
                          ? 'Assign'
                          : suggested
                              ? 'Confirm or change'
                              : 'Change',
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF2563EB))),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text('${_points(program.points)} pts',
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF7C3AED))),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status, required this.count});
  final ReconciliationStatus status;
  final int count;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text('${status.label}: $count',
          style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600, color: color)),
    );
  }
}

class _UploadCard extends StatelessWidget {
  const _UploadCard({required this.onPick});
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) => _Card(
        child: Column(children: [
          const Icon(Icons.picture_as_pdf_rounded,
              size: 48, color: Color(0xFFDC2626)),
          const SizedBox(height: 12),
          const Text('Upload a statement PDF',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B))),
          const SizedBox(height: 6),
          Text(
            'Each statement transaction is listed next to the matching '
            'transaction in the database for the same billing period, with '
            'amounts and reward points compared.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onPick,
            icon: const Icon(Icons.upload_file_rounded),
            label: const Text('Choose PDF'),
          ),
        ]),
      );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF2F2),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFDC2626)),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: const TextStyle(color: Color(0xFF991B1B)))),
        ]),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: child,
      );
}

/// Edits the database reward points of one transaction, per reward cap.
/// Pops `true` once saved.
class _EditRewardsDialog extends StatefulWidget {
  const _EditRewardsDialog({required this.card, required this.row});
  final CreditCardAccount card;
  final ReconciliationRow row;

  @override
  State<_EditRewardsDialog> createState() => _EditRewardsDialogState();
}

class _EditRewardsDialogState extends State<_EditRewardsDialog> {
  List<TransactionRewardEntry> _entries = [];
  List<({int id, String name, bool isBase})> _caps = [];
  final _controllers = <int, TextEditingController>{};

  /// Cap chosen for a transaction that has no reward rows yet.
  int? _newCapId;
  final _newController = TextEditingController(text: '0');
  bool _loading = true;
  bool _saving = false;
  String? _error;

  StatementDbTransaction get _db => widget.row.db!;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _newController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        DirectSqlService.getTransactionRewardEntries(_db.id),
        DirectSqlService.getCreditCardCapOptions(widget.card.id),
      ]);
      if (!mounted) return;
      setState(() {
        _entries = results[0] as List<TransactionRewardEntry>;
        _caps = results[1] as List<({int id, String name, bool isBase})>;
        for (final entry in _entries) {
          if (entry.capId == null) continue;
          _controllers[entry.capId!] =
              TextEditingController(text: _format(entry.rewards));
        }
        if (_editableEntries.isEmpty && _caps.isNotEmpty) {
          _newCapId = _caps.first.id;
        }
        _loading = false;
      });
    } catch (error) {
      debugPrint('[CardStatement] Unable to load reward rows: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Unable to load the reward rows.';
      });
    }
  }

  List<TransactionRewardEntry> get _editableEntries =>
      _entries.where((e) => e.capId != null).toList();

  static String _format(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);

  /// The single points field, when there is exactly one.
  TextEditingController? get _singleField {
    if (_editableEntries.isEmpty) return _newCapId == null ? null : _newController;
    return _editableEntries.length == 1
        ? _controllers[_editableEntries.single.capId!]
        : null;
  }

  Future<void> _save() async {
    final values = <int, double>{};
    if (_editableEntries.isEmpty) {
      final capId = _newCapId;
      final value = double.tryParse(_newController.text.trim());
      if (capId == null || value == null) {
        setState(() => _error = 'Choose a cap and enter the points.');
        return;
      }
      values[capId] = value;
    } else {
      for (final entry in _editableEntries) {
        final value =
            double.tryParse(_controllers[entry.capId!]!.text.trim());
        if (value == null) {
          setState(() => _error = 'Enter a number for ${entry.capName}.');
          return;
        }
        if ((value - entry.rewards).abs() > 0.001) values[entry.capId!] = value;
      }
      if (values.isEmpty) {
        Navigator.pop(context, false);
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await DirectSqlService.setTransactionRewards(
        transactionId: _db.id,
        creditCardId: widget.card.id,
        rewardsByCap: values,
        note: 'Edited from statement review',
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      debugPrint('[CardStatement] Unable to save rewards: $error');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Unable to save: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pdf = widget.row.pdf;
    final single = _singleField;
    return AlertDialog(
      title: const Text('Edit DB rewards'),
      content: SizedBox(
        width: 360,
        child: _loading
            ? const SizedBox(
                height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_db.description,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      '${DateFormat('dd MMM yyyy').format(_db.date)} · '
                      '${_db.isCredit ? '+' : ''}${formatINR(_db.amount)}',
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade600),
                    ),
                    if (pdf != null && !widget.row.rewardsComparable) ...[
                      const SizedBox(height: 10),
                      Text('The statement lists no points per transaction.',
                          style: TextStyle(
                              fontSize: 12, color: Colors.grey.shade700)),
                    ],
                    if (pdf != null && widget.row.rewardsComparable) ...[
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                          child: Text(
                            'Statement: ${_points(widget.row.pdfRewards!)} pts'
                            '${widget.row.bonusPoints != 0 ? ' (row ${_points(pdf.rewards)} + bonus ${_points(widget.row.bonusPoints)})' : ''}',
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFFDC2626)),
                          ),
                        ),
                        if (single != null)
                          TextButton(
                            onPressed: () => setState(() =>
                                single.text = _format(widget.row.pdfRewards!)),
                            child: const Text('Use statement'),
                          ),
                      ]),
                    ],
                    const SizedBox(height: 12),
                    if (_editableEntries.isEmpty) ...[
                      if (_caps.isEmpty)
                        const Text(
                            'This card has no reward caps, so points cannot be '
                            'stored for this transaction.')
                      else ...[
                        Text('No reward rows yet. Choose the cap to record '
                            'the points under.',
                            style: TextStyle(
                                fontSize: 12, color: Colors.grey.shade700)),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<int>(
                          initialValue: _newCapId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                              labelText: 'Cap', border: OutlineInputBorder()),
                          items: [
                            for (final cap in _caps)
                              DropdownMenuItem(
                                  value: cap.id,
                                  child: Text(cap.name,
                                      overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (value) =>
                              setState(() => _newCapId = value),
                        ),
                        const SizedBox(height: 12),
                        _pointsField(_newController, 'Reward points'),
                      ],
                    ] else
                      for (final entry in _editableEntries) ...[
                        _pointsField(
                            _controllers[entry.capId!]!, entry.capName),
                        const SizedBox(height: 12),
                      ],
                    Text(
                      'The card\'s reward point balance is adjusted by the '
                      'difference.',
                      style:
                          TextStyle(fontSize: 11, color: Colors.grey.shade600),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(_error!,
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFFDC2626))),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _loading ||
                  _saving ||
                  (_editableEntries.isEmpty && _caps.isEmpty)
              ? null
              : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Save'),
        ),
      ],
    );
  }

  Widget _pointsField(TextEditingController controller, String label) =>
      TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(
            signed: true, decimal: true),
        decoration: InputDecoration(
          labelText: label,
          suffixText: 'pts',
          border: const OutlineInputBorder(),
        ),
      );
}

/// One planned change in [_ApplyRewardsDialog].
class _PlannedRewardChange {
  _PlannedRewardChange({
    required this.target,
    required this.capId,
    required this.capLabel,
    required this.selected,
  });

  final StatementRewardTarget target;

  /// Cap whose row gets the points; null when it cannot be decided.
  final int? capId;
  final String capLabel;
  bool selected;
}

/// Previews and writes the statement's reward points into the matching DB
/// transactions. Pops the number of transactions updated.
class _ApplyRewardsDialog extends StatefulWidget {
  const _ApplyRewardsDialog({
    required this.card,
    required this.targets,
    required this.untracedBonus,
  });

  final CreditCardAccount card;
  final List<StatementRewardTarget> targets;

  /// Bonus programs not traced to any transaction (cannot be placed).
  final List<StatementBonusProgram> untracedBonus;

  @override
  State<_ApplyRewardsDialog> createState() => _ApplyRewardsDialogState();
}

class _ApplyRewardsDialogState extends State<_ApplyRewardsDialog> {
  List<_PlannedRewardChange> _changes = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _plan();
  }

  Future<void> _plan() async {
    try {
      final entries = await DirectSqlService.getTransactionRewardEntriesFor(
          [for (final t in widget.targets) t.db.id]);
      final caps = await DirectSqlService.getCreditCardCapOptions(widget.card.id);
      final baseCap = caps.where((c) => c.isBase).firstOrNull ?? caps.firstOrNull;
      if (!mounted) return;
      setState(() {
        _changes = [
          for (final target in widget.targets)
            () {
              final rows = (entries[target.db.id] ?? const [])
                  .where((e) => e.capId != null)
                  .toList();
              final int? capId;
              final String label;
              if (rows.length == 1) {
                capId = rows.single.capId;
                label = rows.single.capName;
              } else if (rows.isEmpty && baseCap != null) {
                capId = baseCap.id;
                label = 'New row under ${baseCap.name}';
              } else {
                capId = null;
                label = rows.isEmpty
                    ? 'No reward cap on this card'
                    : '${rows.length} caps: use Edit rewards on the row';
              }
              return _PlannedRewardChange(
                target: target,
                capId: capId,
                capLabel: label,
                selected: capId != null && !target.uncertain,
              );
            }(),
        ];
        _loading = false;
      });
    } catch (error) {
      debugPrint('[CardStatement] Unable to plan reward changes: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Unable to load the reward rows.';
      });
    }
  }

  Iterable<_PlannedRewardChange> get _selected =>
      _changes.where((c) => c.selected && c.capId != null);

  Future<void> _apply() async {
    final selected = _selected.toList();
    if (selected.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await DirectSqlService.setTransactionRewardsBatch(
        creditCardId: widget.card.id,
        rewards: {
          for (final change in selected)
            change.target.db.id: {change.capId!: change.target.target},
        },
        note: 'Set from statement',
      );
      if (mounted) Navigator.pop(context, selected.length);
    } catch (error) {
      debugPrint('[CardStatement] Unable to apply statement rewards: $error');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Unable to save: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final net = _selected.fold<double>(0, (sum, c) => sum + c.target.change);
    return AlertDialog(
      title: const Text('Apply statement rewards'),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(
                height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Sets each DB transaction to the statement\'s points '
                      '(row points + traced bonus). Rows paired by the loose '
                      'amount rule start unticked.',
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 8),
                    for (final change in _changes) _changeTile(change),
                    if (widget.untracedBonus.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Not placed (no matching transaction): '
                        '${widget.untracedBonus.map((p) => '${p.displayName} ${_points(p.points)} pts').join(', ')}',
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey.shade600),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(_error!,
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFFDC2626))),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _loading || _saving || _selected.isEmpty ? null : _apply,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(_selected.isEmpty
                  ? 'Apply'
                  : 'Apply ${_selected.length} (${_points(net)} pts)'),
        ),
      ],
    );
  }

  Widget _changeTile(_PlannedRewardChange change) {
    final target = change.target;
    final pdf = target.rows.first.pdf!;
    final enabled = change.capId != null;
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: enabled && change.selected,
      onChanged: !enabled || _saving
          ? null
          : (value) => setState(() => change.selected = value ?? false),
      title: Text(
        '${DateFormat('dd MMM').format(pdf.date)} · ${target.db.description}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(TextSpan(children: [
            TextSpan(
                text: '${_points(target.db.rewards)} → ',
                style: TextStyle(color: Colors.grey.shade600)),
            TextSpan(
                text: '${_points(target.target)} pts',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, color: Color(0xFF7C3AED))),
            TextSpan(
                text: '  (${_points(target.change)})',
                style: TextStyle(color: Colors.grey.shade600)),
          ])),
          Text(
            [
              change.capLabel,
              if (target.uncertain) 'amount differs, check the pairing',
            ].join(' · '),
            style: TextStyle(
                fontSize: 11,
                color: enabled ? Colors.grey.shade600 : const Color(0xFFDC2626)),
          ),
        ],
      ),
    );
  }
}

/// Result of [_AssignBonusDialog].
class _BonusChoice {
  const _BonusChoice.automatic()
      : transaction = null,
        capIds = const {};
  const _BonusChoice.transaction(StatementPdfTransaction this.transaction)
      : capIds = const {};
  const _BonusChoice.caps(this.capIds) : transaction = null;

  /// The one statement row the program belongs to.
  final StatementPdfTransaction? transaction;

  /// DB caps whose transactions the program covers.
  final Set<int> capIds;
}

enum _BonusMode { automatic, caps, transaction }

/// Chooses where a bonus program's points belong: found automatically, the
/// transactions under some DB caps, or one statement transaction.
class _AssignBonusDialog extends StatefulWidget {
  const _AssignBonusDialog({
    required this.program,
    required this.transactions,
    required this.caps,
    required this.currentTransaction,
    required this.currentCaps,
  });

  final StatementBonusProgram program;
  final List<StatementPdfTransaction> transactions;
  final List<({int id, String name, bool isBase})> caps;
  final StatementPdfTransaction? currentTransaction;
  final Set<int> currentCaps;

  @override
  State<_AssignBonusDialog> createState() => _AssignBonusDialogState();
}

class _AssignBonusDialogState extends State<_AssignBonusDialog> {
  late _BonusMode _mode = widget.currentTransaction != null
      ? _BonusMode.transaction
      : widget.currentCaps.isNotEmpty
          ? _BonusMode.caps
          : _BonusMode.automatic;
  late StatementPdfTransaction? _transaction = widget.currentTransaction;
  late final Set<int> _caps = {...widget.currentCaps};

  bool get _valid => switch (_mode) {
        _BonusMode.automatic => true,
        _BonusMode.caps => _caps.isNotEmpty,
        _BonusMode.transaction => _transaction != null,
      };

  @override
  Widget build(BuildContext context) {
    // Bonuses are earned on spends, so payments and refunds are left out.
    final spends = widget.transactions.where((t) => !t.isCredit).toList();
    final hint = TextStyle(fontSize: 12, color: Colors.grey.shade700);
    return AlertDialog(
      title: Text(widget.program.displayName),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: RadioGroup<_BonusMode>(
            groupValue: _mode,
            onChanged: (value) => setState(() => _mode = value!),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Where do these ${_points(widget.program.points)} pts '
                    'belong?', style: hint),
                const RadioListTile<_BonusMode>(
                  value: _BonusMode.automatic,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('Automatic'),
                  subtitle: Text('The row whose DB points show the bonus'),
                ),
                const RadioListTile<_BonusMode>(
                  value: _BonusMode.caps,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('All transactions under DB caps'),
                  subtitle: Text('For programs that cover many transactions; '
                      'compared as one total'),
                ),
                if (_mode == _BonusMode.caps)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, bottom: 8),
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final cap in widget.caps)
                        FilterChip(
                          label: Text(cap.name,
                              overflow: TextOverflow.ellipsis),
                          selected: _caps.contains(cap.id),
                          onSelected: (on) => setState(() =>
                              on ? _caps.add(cap.id) : _caps.remove(cap.id)),
                        ),
                    ]),
                  ),
                const RadioListTile<_BonusMode>(
                  value: _BonusMode.transaction,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('One transaction'),
                  subtitle: Text('Added to that row\'s statement points'),
                ),
                if (_mode == _BonusMode.transaction)
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: RadioGroup<StatementPdfTransaction?>(
                      groupValue: _transaction,
                      onChanged: (value) =>
                          setState(() => _transaction = value),
                      child: Column(children: [
                        for (final t in spends)
                          RadioListTile<StatementPdfTransaction?>(
                            value: t,
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(t.description,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${DateFormat('dd MMM').format(t.date)} · '
                                '${formatINR(t.amount)} · '
                                '${_points(t.rewards)} pts'),
                          ),
                      ]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: !_valid
              ? null
              : () => Navigator.pop(
                    context,
                    switch (_mode) {
                      _BonusMode.automatic => const _BonusChoice.automatic(),
                      _BonusMode.caps => _BonusChoice.caps({..._caps}),
                      _BonusMode.transaction =>
                        _BonusChoice.transaction(_transaction!),
                    },
                  ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../services/app_data_cache.dart';
import '../services/direct_expense_service.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../utils/statement_period.dart';

enum _RewardGrouping { monthly, statement }

/// Transactions of one calendar month or one billing statement.
class _RewardPeriod {
  _RewardPeriod(this.key, this.label);

  final String key;
  final String label;
  final List<CardRewardTransaction> transactions = [];

  double get spend => transactions.fold(0, (sum, tx) => sum + tx.total);
  double get rewards => transactions.fold(0, (sum, tx) => sum + tx.rewards);
  double get calculatedRewards => transactions.fold(
      0,
      (sum, tx) =>
          sum + (tx.hasRewardRows ? tx.calculatedRewards : tx.rewards));
}

/// Points one transaction earned on one cap, and the cap's usage in the
/// transaction's period up to and including that transaction.
class _TxCapLine {
  const _TxCapLine({
    required this.cap,
    required this.rewards,
    required this.calculatedRewards,
    required this.usedAfter,
    this.combinedUsedAfter,
  });

  final CreditCardCap cap;

  /// Statement points of all caps sharing [cap]'s combined reward cap, up to
  /// and including this transaction; null when the cap is not linked or the
  /// card has no statement cycle.
  final double? combinedUsedAfter;

  /// Points stored for this cap.
  final double rewards;

  /// Points [DirectExpenseService.calculateRewardPoints] gives for this cap.
  final double calculatedRewards;
  final double usedAfter;

  bool get changed => (calculatedRewards - rewards).abs() > 0.001;
}

class RecalculateRewardsScreen extends StatefulWidget {
  const RecalculateRewardsScreen({super.key});

  @override
  State<RecalculateRewardsScreen> createState() =>
      _RecalculateRewardsScreenState();
}

class _RecalculateRewardsScreenState extends State<RecalculateRewardsScreen> {
  List<CreditCardAccount> _cards = [];
  String? _selectedCardId;
  List<CardRewardTransaction> _transactions = [];
  final Set<String> _selected = {};
  final Set<String> _refreshing = {};
  bool _loadingCards = true;
  bool _loadingTransactions = false;
  bool _saving = false;
  String? _error;
  _RewardGrouping _grouping = _RewardGrouping.monthly;

  /// Bill generation day (1-31) of the selected card; null when the card has
  /// none configured, which disables the statement-wise view.
  int? _billDay;

  /// Reward caps of the selected card and the per-cap points each
  /// transaction earned, shown on each transaction row.
  List<CreditCardCap> _caps = [];
  List<CapRewardEntry> _capEntries = [];
  String? _capError;

  List<CardRewardTransaction> get _selectable =>
      _transactions.where((tx) => tx.hasRewardRows).toList();

  bool get _allSelected =>
      _selectable.isNotEmpty && _selected.length == _selectable.length;

  @override
  void initState() {
    super.initState();
    _loadCards();
  }

  Future<void> _loadCards() async {
    try {
      final accounts = await DirectSqlService.getAllActiveAccounts();
      if (!mounted) return;
      setState(() {
        _cards = accounts.creditCardAccounts.where((c) => c.isActive).toList();
        _loadingCards = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCards = false;
        _error = 'Failed to load credit cards: $e';
      });
    }
  }

  Future<void> _loadTransactions(String cardId) async {
    setState(() {
      _selectedCardId = cardId;
      _loadingTransactions = true;
      _error = null;
      _transactions = [];
      _selected.clear();
      _billDay = null;
      _caps = [];
      _capEntries = [];
      _capError = null;
    });
    try {
      final txs = await DirectSqlService.getCreditCardRewardTransactions(cardId);
      int? billDay;
      try {
        billDay = (await DirectSqlService.getCreditCardStatementInfo(cardId))
            .billGenerationDate;
      } catch (_) {
        billDay = null;
      }
      ({List<CreditCardCap> caps, List<CapRewardEntry> entries})? capData;
      String? capError;
      try {
        capData = await DirectSqlService.getCreditCardCapRewardEntries(cardId);
      } catch (e) {
        debugPrint('[RecalculateRewards] Cap details failed: $e');
        capError = '$e';
      }
      if (!mounted || _selectedCardId != cardId) return;
      setState(() {
        _transactions = txs;
        _billDay = billDay;
        _caps = capData?.caps ?? [];
        _capEntries = capData?.entries ?? [];
        _capError = capError;
        if (billDay == null) _grouping = _RewardGrouping.monthly;
        _selected.addAll(txs.where((tx) => tx.rewardsChanged).map((tx) => tx.id));
        _loadingTransactions = false;
      });
    } catch (e) {
      if (!mounted || _selectedCardId != cardId) return;
      setState(() {
        _loadingTransactions = false;
        _error = 'Failed to load transactions: $e';
      });
    }
  }

  /// Re-reads rows from the DB and swaps them into the list without a full reload.
  Future<void> _refetchRows(String cardId, List<String> ids,
      {required bool selectChanged}) async {
    final fresh = await DirectSqlService.getCreditCardRewardTransactions(
      cardId,
      transactionIds: ids,
    );
    if (!mounted || _selectedCardId != cardId) return;
    final byId = {for (final tx in fresh) tx.id: tx};
    setState(() {
      _transactions = [for (final tx in _transactions) byId[tx.id] ?? tx];
      for (final tx in fresh) {
        if (selectChanged && tx.rewardsChanged) {
          _selected.add(tx.id);
        } else {
          _selected.remove(tx.id);
        }
      }
    });
  }

  Future<void> _refreshRow(String txId) async {
    final cardId = _selectedCardId;
    if (cardId == null || _refreshing.contains(txId)) return;
    setState(() => _refreshing.add(txId));
    try {
      await _refetchRows(cardId, [txId], selectChanged: true);
    } catch (e) {
      if (mounted) _showMessage('Refresh failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _refreshing.remove(txId));
    }
  }

  Future<void> _recalculate(List<String> ids) async {
    final cardId = _selectedCardId;
    if (cardId == null || ids.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      final result = await DirectSqlService.recalculateCreditCardRewards(
        creditCardId: cardId,
        transactionIds: ids,
      );
      AppDataCache().invalidateAllTransactionCaches();
      await _refetchRows(cardId, ids, selectChanged: false);
      // Recalculated rows change how much of a combined cap is left for the
      // later transactions in the statement, so refresh those as well.
      if (_caps.any((cap) => cap.isCombinedRewardCap)) {
        final others = _transactions
            .map((tx) => tx.id)
            .where((id) => !ids.contains(id))
            .toList();
        if (others.isNotEmpty) {
          await _refetchRows(cardId, others, selectChanged: true);
        }
      }
      await _reloadCapEntries(cardId);
      if (!mounted) return;
      final skipped =
          result.skipped > 0 ? ', ${result.skipped} skipped' : '';
      _showMessage('${result.updated} transaction(s) updated$skipped');
    } catch (e) {
      if (mounted) _showMessage('Recalculation failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reloadCapEntries(String cardId) async {
    try {
      final capData =
          await DirectSqlService.getCreditCardCapRewardEntries(cardId);
      if (!mounted || _selectedCardId != cardId) return;
      setState(() {
        _caps = capData.caps;
        _capEntries = capData.entries;
        _capError = null;
      });
    } catch (e) {
      // Keep the previous cap details; the rows themselves are refreshed.
      debugPrint('[RecalculateRewards] Cap details reload failed: $e');
    }
  }

  void _showMessage(String text, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor:
            isError ? const Color(0xFFEF4444) : const Color(0xFF1E293B),
      ),
    );
  }

  /// Groups the (newest first) transactions by calendar month, or by billing
  /// statement using [StatementPeriod] (the app-wide statement rule).
  ({String key, String label}) _periodFor(String dateText) {
    final date = DateTime.tryParse(dateText);
    if (date == null) return (key: 'unknown', label: 'Unknown date');
    final billDay = _billDay;
    if (_grouping == _RewardGrouping.statement && billDay != null) {
      final statement = StatementPeriod.forDate(date, billDay);
      return (key: 'S${statement.key}', label: statement.label);
    }
    return (
      key: 'M${DateFormat('yyyy-MM').format(date)}',
      label: DateFormat('MMMM yyyy').format(date),
    );
  }

  List<_RewardPeriod> get _periods {
    final periods = <String, _RewardPeriod>{};
    for (final tx in _transactions) {
      final period = _periodFor(tx.date);
      periods
          .putIfAbsent(period.key, () => _RewardPeriod(period.key, period.label))
          .transactions
          .add(tx);
    }
    return periods.values.toList();
  }

  /// Per transaction: the caps it earned points on, with each cap's running
  /// usage in that month/statement (oldest first, by date then id).
  Map<String, List<_TxCapLine>> get _capLinesByTransaction {
    final capsById = {for (final cap in _caps) cap.id: cap};
    // Rewards are earned on amount + linked charges, as in recalculation.
    final totalById = {for (final tx in _transactions) tx.id: tx.total};
    final entries = _capEntries
        .where((entry) => capsById.containsKey(entry.capId))
        .toList()
      ..sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        if (byDate != 0) return byDate;
        return (int.tryParse(a.transactionId) ?? 0)
            .compareTo(int.tryParse(b.transactionId) ?? 0);
      });
    final running = <String, double>{};
    final result = <String, List<_TxCapLine>>{};
    for (final entry in entries) {
      final usageKey = '${_periodFor(entry.date).key}|${entry.capId}';
      final used = (running[usageKey] ?? 0) + entry.rewards;
      running[usageKey] = used;
      final cap = capsById[entry.capId]!;
      // The combined limit always applies per billing statement, whichever
      // grouping is shown.
      double? combinedUsed;
      final billDay = _billDay;
      final entryDate = DateTime.tryParse(entry.date);
      if (cap.isCombinedRewardCap && billDay != null && entryDate != null) {
        final combinedKey = 'C${cap.combinedRewardCapId}|'
            '${StatementPeriod.forDate(entryDate, billDay).key}';
        combinedUsed = (running[combinedKey] ?? 0) + entry.rewards;
        running[combinedKey] = combinedUsed;
      }
      result.putIfAbsent(entry.transactionId, () => []).add(_TxCapLine(
            cap: cap,
            rewards: entry.rewards,
            calculatedRewards: _cappedCalculation(
              calculated: DirectExpenseService.calculateRewardPoints(
                amount: totalById[entry.transactionId] ?? entry.amount,
                capPercentage: cap.capPercentage,
                rewardPerAmount: cap.rewardPerAmount,
              ),
              cap: cap,
              combinedUsedBefore:
                  combinedUsed == null ? null : combinedUsed - entry.rewards,
            ),
            usedAfter: used,
            combinedUsedAfter: combinedUsed,
          ));
    }
    for (final lines in result.values) {
      lines.sort((a, b) => b.cap.capPercentage.compareTo(a.cap.capPercentage));
    }
    return result;
  }

  /// [calculated] points limited by what is left of the cap's combined reward
  /// cap this statement, as recalculation stores them.
  static double _cappedCalculation({
    required int calculated,
    required CreditCardCap cap,
    required double? combinedUsedBefore,
  }) {
    if (combinedUsedBefore == null || cap.combinedRewardCapTotal <= 0) {
      return calculated.toDouble();
    }
    final left = (cap.combinedRewardCapTotal - combinedUsedBefore).floor();
    if (left <= 0) return 0;
    return (calculated > left ? left : calculated).toDouble();
  }

  void _togglePeriod(_RewardPeriod period, bool? value) {
    final ids = period.transactions
        .where((tx) => tx.hasRewardRows)
        .map((tx) => tx.id);
    setState(() {
      if (value == true) {
        _selected.addAll(ids);
      } else {
        _selected.removeAll(ids);
      }
    });
  }

  void _toggleAll(bool? value) {
    setState(() {
      _selected.clear();
      if (value == true) {
        _selected.addAll(_selectable.map((tx) => tx.id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          'Recalculate Rewards',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B),
          ),
        ),
        centerTitle: true,
      ),
      body: _loadingCards
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _buildCardDropdown(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 8),
                    child: Text(_error!,
                        style: const TextStyle(color: Color(0xFFEF4444))),
                  ),
                Expanded(child: _buildBody()),
              ],
            ),
      bottomNavigationBar: _selectedCardId == null || _transactions.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: _selected.isEmpty || _saving
                        ? null
                        : () => _recalculate(_selected.toList()),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1E293B),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.calculate_outlined),
                    label: Text(
                      _selected.isEmpty
                          ? 'Select transactions'
                          : 'Recalculate Selected (${_selected.length})',
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildCardDropdown() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: DropdownButtonFormField<String>(
        value: _selectedCardId,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: 'Credit Card',
          filled: true,
          fillColor: Colors.white,
          prefixIcon: const Icon(Icons.credit_card_outlined),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Colors.grey.shade200),
          ),
        ),
        hint: const Text('Select a credit card'),
        items: _cards
            .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
            .toList(),
        onChanged: _saving
            ? null
            : (id) {
                if (id != null) _loadTransactions(id);
              },
      ),
    );
  }

  Widget _buildBody() {
    if (_selectedCardId == null) {
      return const Center(
        child: Text('Select a credit card to view its transactions',
            style: TextStyle(color: Color(0xFF6B7280))),
      );
    }
    if (_loadingTransactions) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_transactions.isEmpty) {
      return const Center(
        child: Text('No transactions found',
            style: TextStyle(color: Color(0xFF6B7280))),
      );
    }
    final periods = _periods;
    final capLines = _capLinesByTransaction;
    return Column(
      children: [
        _buildGroupingToggle(),
        if (_capError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(
              'Cap details unavailable: $_capError',
              style: const TextStyle(fontSize: 12, color: Color(0xFFEF4444)),
            ),
          ),
        CheckboxListTile(
          value: _allSelected,
          onChanged: _selectable.isEmpty || _saving ? null : _toggleAll,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(
            'Select all (${_selectable.length})',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            children: [
              for (final period in periods) ...[
                _buildPeriodHeader(period),
                for (final tx in period.transactions) ...[
                  _buildRow(tx, capLines[tx.id] ?? const []),
                  const Divider(height: 1),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildGroupingToggle() {
    final hasBillDay = _billDay != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<_RewardGrouping>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              const ButtonSegment(
                value: _RewardGrouping.monthly,
                label: Text('Month wise'),
                icon: Icon(Icons.calendar_month_outlined, size: 18),
              ),
              ButtonSegment(
                value: _RewardGrouping.statement,
                label: const Text('Statement wise'),
                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                enabled: hasBillDay,
              ),
            ],
            selected: {_grouping},
            onSelectionChanged: (value) =>
                setState(() => _grouping = value.first),
          ),
          if (!hasBillDay)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'No bill generation date set for this card, so only the '
                'month-wise view is available.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPeriodHeader(_RewardPeriod period) {
    final selectableIds = period.transactions
        .where((tx) => tx.hasRewardRows)
        .map((tx) => tx.id)
        .toList();
    final selectedCount = selectableIds.where(_selected.contains).length;
    final bool? checked = selectedCount == 0
        ? false
        : selectedCount == selectableIds.length
            ? true
            : null;
    final rewardsChanged =
        (period.calculatedRewards - period.rewards).abs() > 0.001;
    return Container(
      color: const Color(0xFFE2E8F0),
      padding: const EdgeInsets.fromLTRB(4, 6, 16, 6),
      child: Row(
        children: [
          Checkbox(
            value: checked,
            tristate: true,
            onChanged: selectableIds.isEmpty || _saving
                ? null
                : (_) => _togglePeriod(period, checked != true),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  period.label,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1E293B),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${period.transactions.length} txn · '
                  'Spend ${formatINR(period.spend, decimals: 0)}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
              ],
            ),
          ),
          Text(
            rewardsChanged
                ? '${period.rewards.toStringAsFixed(0)} → '
                    '${period.calculatedRewards.toStringAsFixed(0)} pts'
                : '${period.rewards.toStringAsFixed(0)} pts',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: rewardsChanged
                  ? const Color(0xFFB45309)
                  : const Color(0xFF7C3AED),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCapLine(_TxCapLine line) {
    final cap = line.cap;
    final hasLimit = cap.capTotalAmount > 0;
    final exceeded = hasLimit && line.usedAfter > cap.capTotalAmount;
    final periodWord =
        _grouping == _RewardGrouping.statement ? 'statement' : 'month';
    final percent = formatPlainNumber(cap.capPercentage);
    final rate =
        cap.rewardPerAmount == DirectExpenseService.defaultRewardPerAmount
            ? '$percent%'
            : '$percent pts per ${formatINR(cap.rewardPerAmount, decimals: 0)}';
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${cap.capName.isEmpty ? 'Unnamed cap' : cap.capName}'
                  ' · $rate'
                  ' · ${cap.isBaseRewardCap ? 'Base' : 'Multiplier'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1E293B),
                  ),
                ),
              ),
              Text(
                line.changed
                    ? '+${line.rewards.toStringAsFixed(0)} → '
                        '+${line.calculatedRewards.toStringAsFixed(0)} pts'
                    : '+${line.rewards.toStringAsFixed(0)} pts',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: line.changed
                      ? const Color(0xFFB45309)
                      : const Color(0xFF7C3AED),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            hasLimit
                ? 'Cap used this $periodWord: '
                    '${line.usedAfter.toStringAsFixed(0)} / '
                    '${cap.capTotalAmount.toStringAsFixed(0)}'
                    '${exceeded ? ' (over cap)' : ' · left ${(cap.capTotalAmount - line.usedAfter).toStringAsFixed(0)}'}'
                : 'Cap used this $periodWord: '
                    '${line.usedAfter.toStringAsFixed(0)} (no limit)',
            style: TextStyle(
              fontSize: 11,
              fontWeight: exceeded ? FontWeight.w700 : FontWeight.w400,
              color: exceeded ? const Color(0xFFEF4444) : Colors.grey.shade600,
            ),
          ),
          if (cap.isCombinedRewardCap) _buildCombinedLine(line),
        ],
      ),
    );
  }

  /// CreditCardTransactions.NOTES, e.g. why the combined cap zeroed rewards.
  Widget _buildRewardNote(String text, Color color) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontStyle: FontStyle.italic,
          color: color,
        ),
      ),
    );
  }

  Widget _buildCombinedLine(_TxCapLine line) {
    final cap = line.cap;
    final limit = cap.combinedRewardCapTotal;
    final used = line.combinedUsedAfter;
    final name = cap.combinedRewardCapName.isEmpty
        ? 'Combined cap'
        : cap.combinedRewardCapName;
    final reached = used != null && limit > 0 && used >= limit;
    final text = used == null
        ? 'Shared "$name": ${limit.toStringAsFixed(0)} pts per statement '
            '(no bill day, limit not applied)'
        : 'Shared "$name" this statement: ${used.toStringAsFixed(0)} / '
            '${limit.toStringAsFixed(0)}'
            '${reached ? ' (limit reached)' : ' · left ${(limit - used).toStringAsFixed(0)}'}';
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: reached ? FontWeight.w700 : FontWeight.w500,
          color: reached ? const Color(0xFFEF4444) : const Color(0xFF7C3AED),
        ),
      ),
    );
  }

  Widget _buildRow(CardRewardTransaction tx, List<_TxCapLine> capLines) {
    final canSelect = tx.hasRewardRows;
    final changed = tx.rewardsChanged;
    final amountText = tx.charges > 0
        ? '${formatINR(tx.amount)} + ${formatINR(tx.charges)} = ${formatINR(tx.total)}'
        : formatINR(tx.amount);
    final rewardsText = !canSelect
        ? 'No reward cap linked'
        : changed
            ? 'Rewards: ${tx.rewards.toStringAsFixed(0)} → ${tx.calculatedRewards.toStringAsFixed(0)}'
            : 'Rewards: ${tx.rewards.toStringAsFixed(0)}';
    return Container(
      color: changed ? const Color(0xFFFEF3C7) : null,
      child: CheckboxListTile(
        value: _selected.contains(tx.id),
        onChanged: !canSelect || _saving
            ? null
            : (v) => setState(() {
                  if (v == true) {
                    _selected.add(tx.id);
                  } else {
                    _selected.remove(tx.id);
                  }
                }),
        controlAffinity: ListTileControlAffinity.leading,
        secondary: _refreshing.contains(tx.id)
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                tooltip: 'Recalculate rewards',
                icon: const Icon(Icons.refresh_rounded),
                onPressed:
                    !canSelect || _saving ? null : () => _refreshRow(tx.id),
              ),
        title: Text(
          tx.description.isEmpty ? '(no description)' : tx.description,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              TextSpan(
                text: '${tx.date}\n$amountText\n',
                children: [
                  TextSpan(
                    text: rewardsText,
                    style: changed
                        ? const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFB45309),
                          )
                        : null,
                  ),
                ],
              ),
            ),
            ...capLines.map(_buildCapLine),
            if (tx.rewardNotes.isNotEmpty)
              _buildRewardNote('Note: ${tx.rewardNotes}',
                  const Color(0xFFB91C1C)),
            if (changed &&
                tx.calculatedNotes.isNotEmpty &&
                tx.calculatedNotes != tx.rewardNotes)
              _buildRewardNote('After recalculation: ${tx.calculatedNotes}',
                  const Color(0xFFB45309)),
          ],
        ),
        isThreeLine: true,
      ),
    );
  }
}

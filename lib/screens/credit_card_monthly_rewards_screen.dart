import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../utils/statement_reconciliation.dart';

typedef LoadMonthlyRewards = Future<List<MonthlyCardRewards>> Function(
    String cardId);

const _purple = Color(0xFF7C3AED);
const _ink = Color(0xFF1E293B);
const _muted = Color(0xFF6B7280);

String _points(double value) => value == value.roundToDouble()
    ? NumberFormat.decimalPattern('en_IN').format(value)
    : value.toStringAsFixed(2);

/// Last few months of reward points, for the card details screen. Tapping
/// it opens [CreditCardMonthlyRewardsScreen].
class MonthlyRewardsPreview extends StatefulWidget {
  const MonthlyRewardsPreview({
    super.key,
    required this.card,
    this.months = 6,
    this.loadMonthly = DirectSqlService.getCreditCardMonthlyRewards,
  });

  final CreditCardAccount card;
  final int months;
  final LoadMonthlyRewards loadMonthly;

  @override
  State<MonthlyRewardsPreview> createState() => _MonthlyRewardsPreviewState();
}

class _MonthlyRewardsPreviewState extends State<MonthlyRewardsPreview> {
  late Future<List<MonthlyCardRewards>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loadMonthly(widget.card.id);
  }

  @override
  void didUpdateWidget(MonthlyRewardsPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The details screen rebuilds this on pull-to-refresh.
    if (oldWidget.card.id != widget.card.id) {
      _future = widget.loadMonthly(widget.card.id);
    }
  }

  Future<void> _openAll() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => CreditCardMonthlyRewardsScreen(
          card: widget.card,
          loadMonthly: widget.loadMonthly,
        ),
      ),
    );
    if (mounted) setState(() => _future = widget.loadMonthly(widget.card.id));
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: FutureBuilder<List<MonthlyCardRewards>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
                height: 60, child: Center(child: CircularProgressIndicator()));
          }
          if (snapshot.hasError) {
            debugPrint('[MonthlyRewards] ${snapshot.error}');
            return Row(children: [
              const Expanded(child: Text('Unable to load monthly rewards.')),
              TextButton(
                onPressed: () => setState(
                    () => _future = widget.loadMonthly(widget.card.id)),
                child: const Text('Retry'),
              ),
            ]);
          }
          final all = snapshot.data!;
          final months = all.take(widget.months).toList();
          if (months.isEmpty) {
            return const Text('No reward points recorded for this card yet.');
          }
          final maxPoints = months
              .map((m) => m.points)
              .fold<double>(0, (a, b) => a > b ? a : b);
          final total = all.fold<double>(0, (sum, m) => sum + m.points);
          return Column(
            children: [
              InkWell(
                onTap: _openAll,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(children: [
                    const Expanded(
                      child: Text('Total rewards earned',
                          style: TextStyle(fontSize: 13, color: _muted)),
                    ),
                    Text('${_points(total)} pts',
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: _purple)),
                  ]),
                ),
              ),
              const Divider(height: 8),
              for (final month in months)
                _MonthBar(month: month, maxPoints: maxPoints, onTap: _openAll),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _openAll,
                  icon: const Icon(Icons.chevron_right_rounded),
                  label: const Text('All months & transactions'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// One month as a labelled bar: month, spend, and points scaled to the
/// largest month shown.
class _MonthBar extends StatelessWidget {
  const _MonthBar({
    required this.month,
    required this.maxPoints,
    required this.onTap,
  });

  final MonthlyCardRewards month;
  final double maxPoints;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fraction =
        maxPoints <= 0 ? 0.0 : (month.points / maxPoints).clamp(0.0, 1.0);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          SizedBox(
            width: 64,
            child: Text(DateFormat('MMM yy').format(month.month),
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: _ink)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: fraction.toDouble(),
                    minHeight: 8,
                    backgroundColor: _purple.withValues(alpha: 0.08),
                    valueColor: const AlwaysStoppedAnimation(_purple),
                  ),
                ),
                const SizedBox(height: 2),
                Text('Spent ${formatINR(month.spend)}',
                    style: const TextStyle(fontSize: 11, color: _muted)),
              ],
            ),
          ),
          SizedBox(
            width: 72,
            child: Text('${_points(month.points)} pts',
                textAlign: TextAlign.right,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w700, color: _purple)),
          ),
        ]),
      ),
    );
  }
}

/// Every month's reward points for a card, split by reward cap, with the
/// month's transactions one tap away.
class CreditCardMonthlyRewardsScreen extends StatefulWidget {
  const CreditCardMonthlyRewardsScreen({
    super.key,
    required this.card,
    this.loadMonthly = DirectSqlService.getCreditCardMonthlyRewards,
    this.loadBalance = DirectSqlService.getAvailableCreditCardRewardPoints,
  });

  final CreditCardAccount card;
  final LoadMonthlyRewards loadMonthly;

  /// The card's current point balance (CreditCardDetails).
  final Future<double> Function(String cardId) loadBalance;

  @override
  State<CreditCardMonthlyRewardsScreen> createState() =>
      _CreditCardMonthlyRewardsScreenState();
}

class _CreditCardMonthlyRewardsScreenState
    extends State<CreditCardMonthlyRewardsScreen> {
  List<MonthlyCardRewards> _months = [];

  /// Null when it could not be loaded; the totals still show.
  double? _balance;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final months = await widget.loadMonthly(widget.card.id);
      double? balance;
      try {
        balance = await widget.loadBalance(widget.card.id);
      } catch (error) {
        debugPrint('[MonthlyRewards] Unable to load balance: $error');
      }
      if (!mounted) return;
      setState(() {
        _months = months;
        _balance = balance;
        _loading = false;
      });
    } catch (error) {
      debugPrint('[MonthlyRewards] Unable to load: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _openMonth(MonthlyCardRewards month) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            _MonthTransactionsScreen(card: widget.card, month: month.month),
      ),
    );
    // Points may have been edited elsewhere in the meantime.
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
        centerTitle: true,
        title: Text('${widget.card.name} - Monthly rewards',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Unable to load monthly rewards.'),
                    TextButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (_months.isNotEmpty) ...[
                        _TotalRewardsCard(months: _months, balance: _balance),
                        const SizedBox(height: 16),
                        const Text('By month',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: _ink)),
                        const SizedBox(height: 8),
                      ],
                      if (_months.isEmpty)
                        const Text(
                            'No reward points recorded for this card yet.'),
                      for (final month in _months)
                        _MonthCard(
                            month: month, onOpen: () => _openMonth(month)),
                    ],
                  ),
                ),
    );
  }
}

/// All-time totals for the card: points earned, current balance, spend and
/// points per reward cap.
class _TotalRewardsCard extends StatelessWidget {
  const _TotalRewardsCard({required this.months, required this.balance});
  final List<MonthlyCardRewards> months;
  final double? balance;

  @override
  Widget build(BuildContext context) {
    final earned = months.fold<double>(0, (sum, m) => sum + m.points);
    final spend = months.fold<double>(0, (sum, m) => sum + m.spend);
    final byCap = <String, (double, int)>{};
    for (final month in months) {
      for (final cap in month.caps) {
        final current = byCap[cap.capName] ?? (0.0, 0);
        byCap[cap.capName] =
            (current.$1 + cap.points, current.$2 + cap.transactions);
      }
    }
    final caps = byCap.entries.toList()
      ..sort((a, b) => b.value.$1.compareTo(a.value.$1));
    final oldest = months.last.month;
    final newest = months.first.month;
    final format = DateFormat('MMM yyyy');

    Widget metric(String label, String value, Color color) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(fontSize: 12, color: _muted)),
                const SizedBox(height: 4),
                Text(value,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: color)),
              ],
            ),
          ),
        );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Total rewards',
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w700, color: _ink)),
          const SizedBox(height: 2),
          Text(
            '${format.format(oldest)} - ${format.format(newest)} · '
            '${months.length} months',
            style: const TextStyle(fontSize: 12, color: _muted),
          ),
          const SizedBox(height: 12),
          Row(children: [
            metric('Total earned', '${_points(earned)} pts', _purple),
            const SizedBox(width: 10),
            metric(
              'Current balance',
              balance == null ? '-' : '${_points(balance!)} pts',
              const Color(0xFF15803D),
            ),
          ]),
          const SizedBox(height: 10),
          Text(
            'Spent ${formatINR(spend)} · avg '
            '${_points((earned / months.length).roundToDouble())} pts/month',
            style: const TextStyle(fontSize: 12, color: _muted),
          ),
          if (balance != null && (balance! - earned).abs() >= 1)
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Text(
                'Balance = points earned minus points redeemed or adjusted.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
            ),
          if (caps.isNotEmpty) ...[
            const Divider(height: 24),
            const Text('By reward cap',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: _ink)),
            const SizedBox(height: 4),
            for (final cap in caps)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(
                    child: Text(cap.key,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: _ink)),
                  ),
                  Text('${cap.value.$2} txns',
                      style: const TextStyle(fontSize: 12, color: _muted)),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 72,
                    child: Text('${_points(cap.value.$1)} pts',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _purple)),
                  ),
                ]),
              ),
          ],
        ],
      ),
    );
  }
}

class _MonthCard extends StatelessWidget {
  const _MonthCard({required this.month, required this.onOpen});
  final MonthlyCardRewards month;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    // A Material (not a decorated Container) so the tile's ink shows.
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          // Drop ExpansionTile's divider lines.
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 16),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            title: Text(DateFormat('MMMM yyyy').format(month.month),
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700, color: _ink)),
            subtitle: Text('Spent ${formatINR(month.spend)}',
                style: const TextStyle(fontSize: 12, color: _muted)),
            trailing: Text('${_points(month.points)} pts',
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700, color: _purple)),
            children: [
              if (month.caps.isEmpty)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('No points this month.',
                      style: TextStyle(fontSize: 12, color: _muted)),
                ),
              for (final cap in month.caps)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    Expanded(
                      child: Text(cap.capName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: _ink)),
                    ),
                    Text('${cap.transactions} txns',
                        style: const TextStyle(fontSize: 12, color: _muted)),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 64,
                      child: Text(_points(cap.points),
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _purple)),
                    ),
                  ]),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: onOpen,
                  icon: const Icon(Icons.receipt_long_outlined, size: 18),
                  label: const Text('View transactions'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One month's transactions on the card with the points each earned.
class _MonthTransactionsScreen extends StatefulWidget {
  const _MonthTransactionsScreen({required this.card, required this.month});
  final CreditCardAccount card;
  final DateTime month;

  @override
  State<_MonthTransactionsScreen> createState() =>
      _MonthTransactionsScreenState();
}

class _MonthTransactionsScreenState extends State<_MonthTransactionsScreen> {
  List<StatementDbTransaction> _transactions = [];
  Map<int, String> _capNames = {};
  bool _loading = true;
  bool _failed = false;
  bool _onlyEarning = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final start = DateTime(widget.month.year, widget.month.month);
      final end = DateTime(widget.month.year, widget.month.month + 1, 0);
      final results = await Future.wait([
        DirectSqlService.getCreditCardStatementTransactions(widget.card.id,
            start: start, end: end),
        DirectSqlService.getCreditCardCapOptions(widget.card.id),
      ]);
      if (!mounted) return;
      setState(() {
        // Bill payments to the card earn nothing and only add noise.
        _transactions = (results[0] as List<StatementDbTransaction>)
            .where((t) => !(t.isCredit && t.type == 'transfer'))
            .toList();
        _capNames = {
          for (final cap
              in results[1] as List<({int id, String name, bool isBase})>)
            cap.id: cap.name,
        };
        _loading = false;
      });
    } catch (error) {
      debugPrint('[MonthlyRewards] Unable to load transactions: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _onlyEarning
        ? _transactions.where((t) => t.rewards != 0).toList()
        : _transactions;
    final points = _transactions.fold<double>(0, (sum, t) => sum + t.rewards);
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
        centerTitle: true,
        title: Text(DateFormat('MMMM yyyy').format(widget.month),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Unable to load transactions.'),
                    TextButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      Row(children: [
                        Expanded(
                          child: Text(
                            '${_transactions.length} transactions · '
                            '${_points(points)} pts',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: _ink),
                          ),
                        ),
                        FilterChip(
                          label: const Text('Earning only'),
                          selected: _onlyEarning,
                          onSelected: (value) =>
                              setState(() => _onlyEarning = value),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(children: [
                          if (shown.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(24),
                              child: Text('No transactions.',
                                  style: TextStyle(color: _muted)),
                            ),
                          for (final t in shown)
                            _TransactionRow(
                                transaction: t, capNames: _capNames),
                        ]),
                      ),
                    ],
                  ),
                ),
    );
  }
}

class _TransactionRow extends StatelessWidget {
  const _TransactionRow({required this.transaction, required this.capNames});
  final StatementDbTransaction transaction;
  final Map<int, String> capNames;

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final caps = t.capIds.map((id) => capNames[id] ?? 'Cap $id').join(', ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
      ),
      child: Row(children: [
        SizedBox(
          width: 44,
          child: Text(DateFormat('dd MMM').format(t.date),
              style: const TextStyle(fontSize: 12, color: _muted)),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: _ink)),
              Text(
                caps.isEmpty
                    ? (t.chargesForId != null ? 'Charges' : 'No reward cap')
                    : caps,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: _muted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('${t.isCredit ? '+' : ''}${formatINR(t.amount)}',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: t.isCredit ? const Color(0xFF16A34A) : _ink)),
            Text(t.rewards == 0 ? '-' : '${_points(t.rewards)} pts',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: t.rewards < 0 ? const Color(0xFFDC2626) : _purple)),
          ],
        ),
      ]),
    );
  }
}

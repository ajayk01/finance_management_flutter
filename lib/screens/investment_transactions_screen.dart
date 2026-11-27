import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';

/// All-time deposits and withdrawals of one investment account.
class InvestmentTransactionsScreen extends StatefulWidget {
  const InvestmentTransactionsScreen({super.key, required this.account});

  final InvestmentAccount account;

  @override
  State<InvestmentTransactionsScreen> createState() =>
      _InvestmentTransactionsScreenState();
}

enum _Filter { all, deposit, withdraw, income }

class _InvestmentTransactionsScreenState
    extends State<InvestmentTransactionsScreen> {
  static const _green = Color(0xFF22C55E);
  static const _red = Color(0xFFEF4444);
  static const _text = Color(0xFF1E293B);

  bool _loading = true;
  String? _error;
  List<InvestmentTransaction> _transactions = [];
  _Filter _filter = _Filter.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final txs = await DirectSqlService.getInvestmentAccountTransactions(
        widget.account.id,
      );
      if (!mounted) return;
      setState(() {
        _transactions = txs;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load transactions: $e';
        _loading = false;
      });
    }
  }

  List<InvestmentTransaction> get _visible => switch (_filter) {
        _Filter.all => _transactions,
        _Filter.deposit => _transactions
            .where((t) => t.transactionType == 4 && !t.isOutflow)
            .toList(),
        _Filter.withdraw => _transactions
            .where((t) => t.transactionType == 5 && t.isOutflow)
            .toList(),
        _Filter.income =>
          _transactions.where((t) => t.transactionType == 2).toList(),
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.account.name), elevation: 0),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildSummary(),
                  const SizedBox(height: 16),
                  _buildFilter(),
                  const SizedBox(height: 12),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(_error!, style: const TextStyle(color: _red)),
                    )
                  else
                    ..._buildList(),
                ],
              ),
            ),
    );
  }

  Widget _buildSummary() {
    var moneyIn = 0.0;
    var moneyOut = 0.0;
    for (final t in _transactions) {
      if (t.isOutflow) {
        moneyOut += t.amount;
      } else {
        moneyIn += t.amount;
      }
    }
    final invested = widget.account.currentInvested;
    final current = widget.account.currentValue;

    Widget stat(String label, String value, {Color color = _text}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
              const SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        children: [
          Row(children: [
            stat('Money in', formatINR(moneyIn, decimals: 0)),
            stat('Money out', formatINR(moneyOut, decimals: 0)),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            stat('Current invested', formatINR(invested, decimals: 0)),
            stat(
              'Current value',
              formatINR(current, decimals: 0),
              color: current >= invested ? _green : _red,
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            stat('Transactions', '${_transactions.length}'),
            stat(
              'XIRR',
              '${widget.account.xirr >= 0 ? '+' : ''}'
                  '${widget.account.xirr.toStringAsFixed(1)}%',
              color: widget.account.xirr >= 0 ? _green : _red,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _buildFilter() {
    return SegmentedButton<_Filter>(
      segments: const [
        ButtonSegment(value: _Filter.all, label: Text('All')),
        ButtonSegment(value: _Filter.deposit, label: Text('Deposit')),
        ButtonSegment(value: _Filter.withdraw, label: Text('Withdraw')),
        ButtonSegment(value: _Filter.income, label: Text('Income')),
      ],
      selected: {_filter},
      showSelectedIcon: false,
      onSelectionChanged: (s) => setState(() => _filter = s.first),
    );
  }

  List<Widget> _buildList() {
    final txs = _visible;
    if (txs.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Center(
            child: Text(
              'No transactions',
              style: TextStyle(fontSize: 15, color: Colors.grey.shade600),
            ),
          ),
        ),
      ];
    }

    // Group by year, newest first (the query already sorts by date desc).
    final widgets = <Widget>[];
    int? currentYear;
    for (final t in txs) {
      if (t.date.year != currentYear) {
        currentYear = t.date.year;
        final yearTotal = txs
            .where((x) => x.date.year == currentYear)
            .fold<double>(
                0, (sum, x) => sum + (x.isOutflow ? -x.amount : x.amount));
        widgets.add(Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
          child: Row(
            children: [
              Text(
                '$currentYear',
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Text(
                'Net ${formatINR(yearTotal, decimals: 0)}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ],
          ),
        ));
      }
      widgets.add(_buildRow(t));
    }
    return widgets;
  }

  Widget _buildRow(InvestmentTransaction t) {
    final color = t.isOutflow ? _red : _green;
    // Title prefers notes, then category; the type label always shows below.
    final title = t.notes.isNotEmpty
        ? t.notes
        : (t.categoryName.isNotEmpty ? t.categoryName : t.typeLabel);
    final subtitleParts = [
      DateFormat('dd MMM yyyy').format(t.date),
      t.typeLabel,
      if (t.categoryName.isNotEmpty && title != t.categoryName) t.categoryName,
      if (t.counterpartyAccountName.isNotEmpty)
        t.isOutflow
            ? 'to ${t.counterpartyAccountName}'
            : 'from ${t.counterpartyAccountName}',
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              t.isOutflow ? Icons.south_west : Icons.north_east,
              size: 18,
              color: color,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitleParts.join(' · '),
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
          Text(
            '${t.isOutflow ? '-' : '+'}${formatINR(t.amount, decimals: 0)}',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

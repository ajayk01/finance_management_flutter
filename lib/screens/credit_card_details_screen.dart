import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../widgets/credit_card_cap_carousel.dart';
import '../widgets/expense_pie_chart.dart';
import '../services/app_data_cache.dart';
import 'add_account_screen.dart';
import 'add_card_details_screen.dart';
import 'add_combined_reward_cap_screen.dart';
import 'add_credit_cap_screen.dart';
import 'credit_card_monthly_rewards_screen.dart';
import 'credit_card_statement_screen.dart';
import 'pay_cc_bill_screen.dart';
import 'reward_redemption_setup_screen.dart';
import 'reward_point_redemption_screen.dart';

typedef LoadCardTotalTransactions = Future<List<TransactionModel>> Function(
    String);

class CreditCardDetailsScreen extends StatefulWidget {
  const CreditCardDetailsScreen({
    super.key,
    this.loadCards = DirectSqlService.getCreditCardOverviewAccounts,
    this.loadDetails = DirectSqlService.getCreditCardDetails,
    this.loadTransactions = DirectSqlService.getCreditCardTotalTransactions,
    this.loadTotals = DirectSqlService.getAllCreditCardTotals,
  });

  final Future<List<CreditCardAccount>> Function() loadCards;
  final Future<CreditCardDetailData> Function(String) loadDetails;
  final LoadCardTotalTransactions loadTransactions;
  final Future<CreditCardAllTimeTotals> Function() loadTotals;

  @override
  State<CreditCardDetailsScreen> createState() =>
      _CreditCardDetailsScreenState();
}

class _CreditCardDetailsScreenState extends State<CreditCardDetailsScreen> {
  List<CreditCardAccount> _cards = [];
  bool _loading = true;
  bool _failed = false;
  CreditCardAllTimeTotals? _totals;
  bool _totalsFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
      _totals = null;
      _totalsFailed = false;
    });
    try {
      final cards = await widget.loadCards();
      if (!mounted) return;
      setState(() {
        _cards = cards;
        _loading = false;
      });
      await _loadTotals();
    } catch (error) {
      debugPrint('[CreditCardDetails] Unable to load cards: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _loadTotals() async {
    setState(() {
      _totalsFailed = false;
      _totals = null;
    });
    try {
      final totals = await widget.loadTotals();
      if (mounted) setState(() => _totals = totals);
    } catch (error) {
      debugPrint('[CreditCardDetails] Unable to load all-card totals: $error');
      if (mounted) setState(() => _totalsFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: _appBar('Credit Card Details'),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Credit card actions',
        backgroundColor: const Color(0xFF3B3BF9),
        elevation: 4,
        shape: const CircleBorder(),
        child: const Icon(Icons.add, color: Colors.white, size: 28),
        onPressed: () async {
          await Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const CreditCardActionsScreen(),
              ));
          if (mounted) await _load();
        },
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? _LoadError(
                  message: 'Unable to load credit cards.', retry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
                    children: [
                      _Heading('Credit cards (${_cards.length})'),
                      const Text('Includes active and inactive cards.',
                          style: TextStyle(color: Color(0xFF6B7280))),
                      const SizedBox(height: 16),
                      if (_cards.isEmpty)
                        const Text('No credit card accounts found.'),
                      if (_cards.isNotEmpty)
                        Material(
                          color: const Color(0xFF6C1A1A),
                          borderRadius: BorderRadius.circular(20),
                          clipBehavior: Clip.antiAlias,
                          child: Ink(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color(0xFF3B0D0D),
                                  Color(0xFF6C1A1A),
                                  Color(0xFFB82D2D),
                                  Color(0xFFF93B3B)
                                ],
                                stops: [0, 0.3, 0.6, 1],
                              ),
                            ),
                            child: SizedBox(
                              key: const ValueKey('credit-card-list-panel'),
                              height: MediaQuery.sizeOf(context).height * 0.4,
                              child: ListView.separated(
                                key: const ValueKey('credit-card-list'),
                                primary: false,
                                padding: const EdgeInsets.all(20),
                                itemCount: _cards.length,
                                separatorBuilder: (_, __) => Divider(
                                  height: 16,
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                                itemBuilder: (_, index) =>
                                    _buildCardRow(_cards[index]),
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(height: 24),
                      const _Heading('All-card charges & income'),
                      const Text('All time - includes inactive cards.',
                          style: TextStyle(
                              fontSize: 12, color: Color(0xFF6B7280))),
                      const SizedBox(height: 12),
                      if (_totalsFailed)
                        _LoadError(
                            message: 'Unable to load all-card totals.',
                            retry: _loadTotals)
                      else if (_totals == null)
                        const Center(child: CircularProgressIndicator())
                      else
                        _AllCardTotalsChart(totals: _totals!),
                    ],
                  ),
                ),
    );
  }

  Widget _buildCardRow(CreditCardAccount card) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => CreditCardAccountDetailsScreen(
              card: card,
              loadDetails: widget.loadDetails,
              loadTransactions: widget.loadTransactions,
            ),
          )),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.credit_card_outlined,
                  color: Colors.white, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(card.name,
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white)),
            ),
            const SizedBox(width: 12),
            Text(formatINR(card.usedAmount),
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white)),
          ],
        ),
      ),
    );
  }
}

class _AllCardTotalsChart extends StatelessWidget {
  const _AllCardTotalsChart({required this.totals});
  final CreditCardAllTimeTotals totals;

  @override
  Widget build(BuildContext context) {
    final charges = totals.charges.clamp(0, double.infinity).toDouble();
    final income = totals.income.clamp(0, double.infinity).toDouble();
    final sum = charges + income;
    return _Panel(
        child: Column(
      children: [
        if (sum == 0)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text('No positive charges or income to chart.'),
          )
        else
          AmountDonutChart(segments: [
            (name: 'Charges', amount: charges, color: const Color(0xFFE53935)),
            (name: 'Income', amount: income, color: const Color(0xFF22C55E)),
          ]),
        const SizedBox(height: 16),
        _Metrics(items: [
          ('Total charges', formatINR(totals.charges)),
          ('Total income', formatINR(totals.income)),
        ]),
        if (totals.charges < 0 || totals.income < 0) ...[
          const SizedBox(height: 8),
          const Text(
              'Negative net totals are shown above but excluded from pie slices.',
              style: TextStyle(fontSize: 12, color: Color(0xFF6B7280))),
        ],
      ],
    ));
  }
}

class CreditCardActionsScreen extends StatefulWidget {
  const CreditCardActionsScreen({super.key});

  @override
  State<CreditCardActionsScreen> createState() =>
      _CreditCardActionsScreenState();
}

class _CreditCardActionsScreenState extends State<CreditCardActionsScreen> {
  int _selected = 1;
  bool _submitting = false;
  final _visited = <int>{1};
  static const _labels = [
    'Pay CC Bill',
    'Add Credit Card Details',
    'Secure Card Details',
    'Add Credit Cap',
    'Add Combined Cap',
    'Reward Redemption Setup',
    'Redeem Rewards',
  ];

  @override
  void dispose() {
    AppDataCache().invalidateAllTransactionCaches();
    super.dispose();
  }

  Widget _form(int index) {
    switch (index) {
      case 0:
        return PayCcBillSheet(
            embedded: true, onSubmittingChanged: _setSubmitting);
      case 1:
        return AddAccountScreen(
            initialAccountType: 1,
            embedded: true,
            onSubmittingChanged: _setSubmitting);
      case 2:
        return AddCardDetailsSheet(
            embedded: true, onSubmittingChanged: _setSubmitting);
      case 3:
        return AddCreditCapSheet(
            embedded: true, onSubmittingChanged: _setSubmitting);
      case 4:
        return AddCombinedRewardCapSheet(
            embedded: true, onSubmittingChanged: _setSubmitting);
      case 5:
        return RewardRedemptionSetupScreen(
            embedded: true, onSubmittingChanged: _setSubmitting);
      default:
        return RewardPointRedemptionScreen(
            embedded: true, onSubmittingChanged: _setSubmitting);
    }
  }

  void _setSubmitting(bool value) {
    if (mounted) setState(() => _submitting = value);
  }

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: Colors.grey.shade200),
    );
    return Theme(
      data: Theme.of(context).copyWith(
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
              borderSide:
                  const BorderSide(color: Color(0xFF1E293B), width: 1.5)),
          errorBorder: border.copyWith(
              borderSide: const BorderSide(color: Color(0xFFEF4444))),
        ),
      ),
      child: PopScope(
        canPop: !_submitting,
        child: Scaffold(
          backgroundColor: const Color(0xFFF5F5F8),
          appBar: AppBar(
            backgroundColor: Colors.white,
            elevation: 0,
            centerTitle: true,
            leading: IconButton(
              onPressed: _submitting ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
            ),
            title: const Text('Credit Card Actions',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                )),
          ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFEEEEF0),
                    borderRadius: BorderRadius.circular(30),
                  ),
                  padding: const EdgeInsets.all(4),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      for (var index = 0; index < _labels.length; index++)
                        Semantics(
                          selected: _selected == index,
                          button: true,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(26),
                            onTap: _submitting
                                ? null
                                : () {
                                    FocusManager.instance.primaryFocus
                                        ?.unfocus();
                                    setState(() {
                                      _selected = index;
                                      _visited.add(index);
                                    });
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 10, horizontal: 16),
                              decoration: BoxDecoration(
                                color: _selected == index
                                    ? Colors.black
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(26),
                              ),
                              child: Text(_labels[index],
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _selected == index
                                        ? Colors.white
                                        : Colors.grey.shade600,
                                  )),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
              Expanded(
                  child: IndexedStack(
                index: _selected,
                children: [
                  for (var index = 0; index < _labels.length; index++)
                    _visited.contains(index)
                        ? _form(index)
                        : const SizedBox.shrink(),
                ],
              )),
            ],
          ),
        ),
      ),
    );
  }
}

class CreditCardAccountDetailsScreen extends StatefulWidget {
  const CreditCardAccountDetailsScreen({
    super.key,
    required this.card,
    this.loadDetails = DirectSqlService.getCreditCardDetails,
    this.loadTransactions = DirectSqlService.getCreditCardTotalTransactions,
  });

  final CreditCardAccount card;
  final Future<CreditCardDetailData> Function(String) loadDetails;
  final LoadCardTotalTransactions loadTransactions;

  @override
  State<CreditCardAccountDetailsScreen> createState() =>
      _CreditCardAccountDetailsScreenState();
}

class _CreditCardAccountDetailsScreenState
    extends State<CreditCardAccountDetailsScreen> {
  CreditCardDetailData? _details;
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
      final details = await widget.loadDetails(widget.card.id);
      if (!mounted) return;
      setState(() {
        _details = details;
        _loading = false;
      });
    } catch (error) {
      debugPrint('[CreditCardDetails] Unable to load card details: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: _appBar(widget.card.name),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? _LoadError(
                  message: 'Unable to load credit card details.', retry: _load)
              : _buildDetails(_details!),
    );
  }

  Widget _buildDetails(CreditCardDetailData details) {
    void openTotals() {
      Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => CreditCardTotalTransactionsScreen(
              card: widget.card,
              loadTransactions: widget.loadTransactions,
            ),
          ));
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          if (details.rewardPoints != null) ...[
            _RewardPointsPanel(
              points: details.rewardPoints!,
              methods: details.redemptionMethods,
            ),
            const SizedBox(height: 24),
          ],
          InkWell(
            onTap: openTotals,
            child: const Row(children: [
              Expanded(child: _Heading('All-time totals')),
              Icon(Icons.chevron_right_rounded, color: Color(0xFF2563EB)),
            ]),
          ),
          const SizedBox(height: 10),
          _Panel(
              child: _Metrics(onTap: (_) => openTotals(), items: [
            ('Total charges', formatINR(details.totalCharges)),
            ('Total income', formatINR(details.totalIncome)),
          ])),
          const Text(
            'Charges: expenses in the Charges category paid from this card. '
            'Income: income transactions credited to this card. '
            'Bill payments and transfers are excluded.',
            style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
          ),
          const SizedBox(height: 24),
          _Heading('Credit card caps (${details.caps.length})'),
          const SizedBox(height: 10),
          if (details.caps.isEmpty)
            const Text('No caps configured for this card.'),
          if (details.caps.isNotEmpty)
            CreditCardCapCarousel(
              caps: details.caps,
              showConfiguration: true,
              showStatementMetrics: details.hasStatementCaps,
            ),
          const SizedBox(height: 24),
          _Heading(
              'Reward redemption methods (${details.redemptionMethods.length})'),
          const SizedBox(height: 10),
          if (details.redemptionMethods.isEmpty)
            const Text('No redemption methods configured for this card.'),
          for (final method in details.redemptionMethods)
            _Panel(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Heading(method.name),
                const SizedBox(height: 12),
                _Metrics(items: [
                  (
                    'Value per point',
                    formatINR(method.valuePerPoint.toDouble())
                  ),
                  ('Redemption charges', formatINR(method.charges.toDouble())),
                  ('Maximum redemption', '${method.maxPercentage}%'),
                ]),
              ],
            )),
          const SizedBox(height: 24),
          const _Heading('Monthly rewards'),
          const SizedBox(height: 10),
          // Keyed to the loaded details so pull-to-refresh reloads it too.
          MonthlyRewardsPreview(key: ObjectKey(details), card: widget.card),
          const SizedBox(height: 24),
          const _Heading('Statement'),
          const SizedBox(height: 10),
          _Panel(
            child: InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => CreditCardStatementScreen(card: widget.card),
                ),
              ),
              child: const Row(children: [
                Icon(Icons.picture_as_pdf_rounded, color: Color(0xFFDC2626)),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('View statement',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1E293B))),
                      SizedBox(height: 2),
                      Text('Upload a statement PDF and compare it with the DB',
                          style: TextStyle(
                              fontSize: 12, color: Color(0xFF6B7280))),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: Color(0xFF2563EB)),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

/// The card's current reward point balance (CreditCardDetails), with its
/// value through the best-paying redemption method when one is set up.
class _RewardPointsPanel extends StatelessWidget {
  const _RewardPointsPanel({required this.points, required this.methods});
  final double points;
  final List<RewardRedemptionMethod> methods;

  @override
  Widget build(BuildContext context) {
    final best = methods.isEmpty
        ? null
        : methods.reduce((a, b) => b.valuePerPoint > a.valuePerPoint ? b : a);
    final text = points == points.roundToDouble()
        ? NumberFormat.decimalPattern('en_IN').format(points)
        : points.toStringAsFixed(2);
    return _Panel(
      child: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: const Color(0xFF7C3AED).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(Icons.stars_rounded, color: Color(0xFF7C3AED)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Reward points',
                  style: TextStyle(fontSize: 13, color: Color(0xFF6B7280))),
              const SizedBox(height: 2),
              Text(text,
                  style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF7C3AED))),
              if (best != null && best.valuePerPoint > 0)
                Text(
                  'Worth ${formatINR(points * best.valuePerPoint.toDouble())} '
                  'via ${best.name} '
                  '(${formatINR(best.valuePerPoint.toDouble())}/pt)',
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                ),
            ],
          ),
        ),
      ]),
    );
  }
}

AppBar _appBar(String title) => AppBar(
      backgroundColor: Colors.white,
      foregroundColor: const Color(0xFF1E293B),
      elevation: 0,
      centerTitle: true,
      title: Text(title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
          )),
    );

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B)),
      );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: child,
      );
}

class _Metrics extends StatelessWidget {
  const _Metrics({required this.items, this.onTap});
  final List<(String, String)> items;
  final void Function(int)? onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) => Wrap(
          spacing: 12,
          runSpacing: 14,
          children: [
            for (final entry in items.asMap().entries)
              SizedBox(
                width: (constraints.maxWidth - 12) / 2,
                child: Material(
                  color: _metricColor(entry.value.$1).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: onTap == null ? null : () => onTap!(entry.key),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(entry.value.$1,
                              style: const TextStyle(
                                  fontSize: 12, color: Color(0xFF6B7280))),
                          const SizedBox(height: 4),
                          Text(entry.value.$2,
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: _metricColor(entry.value.$1))),
                          if (onTap != null)
                            const Text('View transactions',
                                style: TextStyle(
                                    fontSize: 11, color: Color(0xFF6B7280))),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
}

Color _metricColor(String label) {
  if (label.toLowerCase().contains('charges') || label == 'Current used') {
    return const Color(0xFFDC2626);
  }
  if (label == 'Total income' || label == 'Remaining') {
    return const Color(0xFF15803D);
  }
  if (label.toLowerCase().contains('reward') ||
      label.toLowerCase().contains('redemption')) {
    return const Color(0xFF7C3AED);
  }
  return const Color(0xFF2563EB);
}

class CreditCardTotalTransactionsScreen extends StatefulWidget {
  const CreditCardTotalTransactionsScreen({
    super.key,
    required this.card,
    this.loadTransactions = DirectSqlService.getCreditCardTotalTransactions,
  });

  final CreditCardAccount card;
  final LoadCardTotalTransactions loadTransactions;

  @override
  State<CreditCardTotalTransactionsScreen> createState() =>
      _CreditCardTotalTransactionsScreenState();
}

class _CreditCardTotalTransactionsScreenState
    extends State<CreditCardTotalTransactionsScreen> {
  List<TransactionModel> _transactions = [];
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
      final transactions = await widget.loadTransactions(widget.card.id);
      if (!mounted) return;
      setState(() {
        _transactions = transactions;
        _loading = false;
      });
    } catch (error) {
      debugPrint(
          '[CreditCardDetails] Unable to load total transactions: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<TransactionModel>>{};
    for (final transaction in _transactions) {
      groups.putIfAbsent(transaction.date, () => []).add(transaction);
    }
    final dates = groups.keys.toList()..sort((a, b) => b.compareTo(a));
    double total(String type) => _transactions
        .where((t) => t.type == type)
        .fold<double>(0, (sum, t) => sum + t.amount);
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: _appBar('${widget.card.name} - All-time totals'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? _LoadError(
                  message: 'Unable to load transactions.', retry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(20),
                    children: [
                      _Panel(
                          child: _Metrics(items: [
                        ('Total charges', formatINR(total('expense'))),
                        ('Total income', formatINR(total('income'))),
                      ])),
                      Text('${_transactions.length} transactions - all time',
                          style: TextStyle(
                              fontSize: 12, color: Colors.grey.shade500)),
                      const SizedBox(height: 16),
                      if (_transactions.isEmpty)
                        const Text(
                            'No Charges-category expenses or income transactions found.'),
                      for (final date in dates) ...[
                        _TransactionDateHeader(date: date),
                        for (final transaction in groups[date]!)
                          _TotalTransactionTile(
                            transaction: transaction,
                            accountName: widget.card.name,
                          ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
    );
  }
}

class _TransactionDateHeader extends StatelessWidget {
  const _TransactionDateHeader({required this.date});
  final String date;

  @override
  Widget build(BuildContext context) {
    final day = DateTime.parse(date);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Text('${day.day}',
              style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                  height: 1)),
          const SizedBox(width: 8),
          Text(
              '${DateFormat('EEE').format(day)}  ${DateFormat('MM.yyyy').format(day)}',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: Colors.grey.shade500,
                  height: 1)),
          const SizedBox(width: 12),
          Expanded(child: Container(height: 1, color: Colors.grey.shade200)),
        ],
      ),
    );
  }
}

class _TotalTransactionTile extends StatelessWidget {
  const _TotalTransactionTile({
    required this.transaction,
    required this.accountName,
  });
  final TransactionModel transaction;
  final String accountName;

  @override
  Widget build(BuildContext context) {
    final income = transaction.type == 'income';
    final color = income ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    final amount = transaction.amount;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
                income ? Icons.trending_up : Icons.receipt_long_outlined,
                size: 20,
                color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 14 * 1.3 * 2),
                child: SingleChildScrollView(
                    child: Text(
                  transaction.description.trim().isEmpty
                      ? transaction.category ?? (income ? 'Income' : 'Charges')
                      : transaction.description,
                  style: const TextStyle(
                      fontSize: 14,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1E293B)),
                )),
              ),
              const SizedBox(height: 2),
              Text(
                  '${transaction.category ?? (income ? 'Income' : 'Charges')} · $accountName',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
            ],
          )),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                  '${!income && amount < 0 ? '-' : ''}${formatINR(amount.abs())}',
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600, color: color)),
              const SizedBox(height: 2),
              Text(income ? 'Income' : 'Expense',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
            ],
          ),
        ],
      ),
    );
  }
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.message, required this.retry});
  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message),
            TextButton(onPressed: retry, child: const Text('Retry')),
          ],
        ),
      );
}

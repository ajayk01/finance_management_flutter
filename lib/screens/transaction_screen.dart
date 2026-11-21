import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../models/models.dart';
import '../services/app_data_cache.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../utils/statement_period.dart';
import '../widgets/credit_card_cap_carousel.dart';
import '../widgets/overview_bar_chart.dart';
import 'add_transaction_screen.dart';
import 'reward_point_redemption_screen.dart';

// ─── Data Models ─────────────────────────────────────────────

enum TransactionType { expense, income, transfer, investment }

class Transaction {
  final String title;
  final String subtitle;
  final double amount;
  final TransactionType type;
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String? avatarUrl;
  final String account;
  final TransactionModel? model;
  final double? closingBalance;

  /// Total of the "Charges for <id>" rows folded into this transaction.
  /// [amount] already includes it; [model] stays the original base row.
  final double charges;
  final List<TransactionModel> chargeModels;

  const Transaction({
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.type,
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    this.avatarUrl,
    this.account = 'Chase Bank',
    this.model,
    this.closingBalance,
    this.charges = 0,
    this.chargeModels = const [],
  });

  String get typeLabel {
    switch (type) {
      case TransactionType.expense:
        return 'Expense';
      case TransactionType.income:
        return 'Income';
      case TransactionType.transfer:
        return 'Transfer';
      case TransactionType.investment:
        return 'Investment';
    }
  }
}

class DayGroup {
  final int day;
  final String weekday;
  final String monthYear;
  final List<Transaction> transactions;

  const DayGroup({
    required this.day,
    required this.weekday,
    required this.monthYear,
    required this.transactions,
  });
}

// ─── Spend Category for the bar ──────────────────────────────

class _SpendCategory {
  final String name;
  final double amount;
  final Color color;

  const _SpendCategory(this.name, this.amount, this.color);
}

// ─── Screen ──────────────────────────────────────────────────

class TransactionScreen extends StatefulWidget {
  final String? initialAccount;

  /// Bump to make the screen reload after a transaction is added elsewhere.
  final int refreshToken;

  const TransactionScreen({
    super.key,
    this.initialAccount,
    this.refreshToken = 0,
  });

  @override
  State<TransactionScreen> createState() => _TransactionScreenState();
}

class _TransactionScreenState extends State<TransactionScreen> {
  String _selectedFilter = 'All';
  DateTime _currentDate = DateTime.now();
  String _selectedAccount = 'All';

  bool _loading = true;
  int _loadSeq = 0;
  bool _deleting = false;
  List<TransactionModel> _transactions = [];
  List<BankAccount> _bankAccounts = [];
  List<CreditCardAccount> _creditCardAccounts = [];
  List<CreditCardCap> _creditCardCaps = [];
  Map<String, double> _bankBalancesAtMonthEnd = {};
  Map<String, double> _apiExpenseByCategory = {};
  Map<String, double> _apiIncomeByCategory = {};
  double _totalIncome = 0;
  double _totalExpense = 0;
  double _totalInvestment = 0;
  CreditCardAccount? _statementCard;
  DateTime? _statementStartDate;
  DateTime? _statementEndDate;
  double? _statementTotalUsed;
  // Credit card view: billing statement range (true) or calendar month.
  bool _statementWise = true;

  @override
  void initState() {
    super.initState();
    if (widget.initialAccount != null) {
      _selectedAccount = widget.initialAccount!;
    }
    _loadTransactions();
  }

  @override
  void didUpdateWidget(TransactionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken != oldWidget.refreshToken) {
      _refreshTransactions();
    }
  }

  Future<void> _loadTransactions() async {
    final month = DateFormat('MMM').format(_currentDate).toLowerCase();
    final year = _currentDate.year.toString();
    final cache = AppDataCache();

    final cachedMonthlyExp =
        cache.getCachedMonthlyExpenseByCategory(month, year) ?? {};
    final cachedMonthlyInc =
        cache.getCachedMonthlyIncomeByCategory(month, year) ?? {};
    final cachedTotalIncome = cache.getCachedTotalIncome(month, year) ?? 0;
    final cachedTotalExpense = cache.getCachedTotalExpense(month, year) ?? 0;
    final cachedTotalInvestment =
        cache.getCachedTotalInvestment(month, year) ?? 0;

    // Show cached data immediately as placeholder (non-blocking)
    if (cache.hasTransactionCache(month, year)) {
      final cachedTx = cache.getCachedTransactions(month, year)!;
      final cachedExp = cachedMonthlyExp.isNotEmpty
          ? cachedMonthlyExp
          : (cache.getCachedExpenseByCategory(month, year) ?? {});
      final cachedInc = cachedMonthlyInc.isNotEmpty
          ? cachedMonthlyInc
          : (cache.getCachedIncomeByCategory(month, year) ?? {});
      setState(() {
        _transactions = cachedTx;
        _bankAccounts = cache.bankAccounts;
        _creditCardAccounts = cache.creditCardAccounts;
        _apiExpenseByCategory = cachedExp;
        _apiIncomeByCategory = cachedInc;
        _totalIncome = cachedTotalIncome;
        _totalExpense = cachedTotalExpense;
        _totalInvestment = cachedTotalInvestment;
        _loading = false;
      });
    } else if (cache.hasAccountsSnapshot ||
        cache.hasMonthlySummaryCache(month, year)) {
      // Show available summary/account cache while transactions are loading.
      setState(() {
        _bankAccounts = cache.bankAccounts;
        _creditCardAccounts = cache.creditCardAccounts;
        _apiExpenseByCategory = cachedMonthlyExp;
        _apiIncomeByCategory = cachedMonthlyInc;
        _totalIncome = cachedTotalIncome;
        _totalExpense = cachedTotalExpense;
        _totalInvestment = cachedTotalInvestment;
        _loading = true;
      });
    } else {
      setState(() => _loading = true);
    }

    // Always fetch fresh data from API
    await _fetchAndUpdateTransactions(month, year, cache);
  }

  Future<void> _fetchAndUpdateTransactions(
      String month, String year, AppDataCache cache) async {
    final loadSeq = ++_loadSeq;
    try {
      final shouldFetchAccounts = !cache.hasAccountsSnapshot;
      final shouldFetchMonthly = !cache.hasMonthlySummaryCache(month, year);

      // Single shared DB connection: parallel queries queue and can time out,
      // which left the previous month's list on screen. Run them in sequence.
      final txList = await DirectSqlService.getAllTransactions(month, year);
      final creditCardCaps = await DirectSqlService.getAllCreditCardCaps(
          referenceDate: _currentDate);
      final bankBalancesAtMonthEnd =
          await DirectSqlService.getBankBalancesAtMonthEnd(month, year)
              .catchError((_) => <String, double>{});
      final ActiveAccountsResult? accountsData = shouldFetchAccounts
          ? await DirectSqlService.getAllActiveAccounts()
          : null;
      final ({
        List<Category> categories,
        double totalIncome,
        double totalExpense,
        double totalInvestment
      })? monthlyData = shouldFetchMonthly
          ? await DirectSqlService.getExpenseCategories(month, year)
          : null;

      // A newer month selection superseded this request.
      if (loadSeq != _loadSeq) return;

      // Update cache with fresh accounts
      if (accountsData != null) {
        cache.updateAccountsFromModels(
          bankAccounts: accountsData.bankAccounts,
          creditCardAccounts: accountsData.creditCardAccounts,
          investmentAccounts: accountsData.investmentAccounts,
        );
      }
      final banks = cache.bankAccounts;
      final cards = cache.creditCardAccounts;

      Map<String, double> expByCat;
      Map<String, double> incByCat;
      double totalIncome;
      double totalExpense;
      double totalInvestment;

      if (shouldFetchMonthly) {
        expByCat = <String, double>{};
        incByCat = <String, double>{};
        for (final category in monthlyData?.categories ?? const <Category>[]) {
          if (category.amount <= 0) continue;
          if (category.type == 'expense') {
            expByCat[category.name] =
                (expByCat[category.name] ?? 0) + category.amount;
          } else if (category.type == 'income') {
            incByCat[category.name] =
                (incByCat[category.name] ?? 0) + category.amount;
          }
        }

        totalIncome = monthlyData?.totalIncome ?? 0;
        totalExpense = monthlyData?.totalExpense ?? 0;
        totalInvestment = monthlyData?.totalInvestment ?? 0;

        cache.updateMonthlySummaryCache(
          month: month,
          year: year,
          expenseByCategory: expByCat,
          incomeByCategory: incByCat,
          totalIncome: totalIncome,
          totalExpense: totalExpense,
          totalInvestment: totalInvestment,
        );
      } else {
        expByCat = Map.of(
            cache.getCachedMonthlyExpenseByCategory(month, year) ??
                cache.getCachedExpenseByCategory(month, year) ??
                {});
        incByCat = Map.of(cache.getCachedMonthlyIncomeByCategory(month, year) ??
            cache.getCachedIncomeByCategory(month, year) ??
            {});
        totalIncome = cache.getCachedTotalIncome(month, year) ?? 0;
        totalExpense = cache.getCachedTotalExpense(month, year) ?? 0;
        totalInvestment = cache.getCachedTotalInvestment(month, year) ?? 0;
      }

      // Store in cache
      cache.updateTransactionCache(
        month: month,
        year: year,
        transactions: txList,
        expenseByCategory: expByCat,
        incomeByCategory: incByCat,
      );

      // Store credit card caps in cache
      cache.setCreditCardCaps(creditCardCaps);

      final selectedCard = cards
          .where((account) => account.name == _selectedAccount)
          .firstOrNull;
      if (_statementWise &&
          selectedCard != null &&
          _statementCard?.id != selectedCard.id) {
        if (mounted) {
          setState(() {
            _bankAccounts = banks;
            _creditCardAccounts = cards;
          });
        }
        await _showStatementTransactions(selectedCard, _currentDate,
            openCurrentCycle: true);
        return;
      }

      if (mounted) {
        setState(() {
          _transactions = txList;
          _bankAccounts = banks;
          _creditCardAccounts = cards;
          _creditCardCaps = creditCardCaps;
          _bankBalancesAtMonthEnd = bankBalancesAtMonthEnd;
          _apiExpenseByCategory = expByCat;
          _apiIncomeByCategory = incByCat;
          _totalIncome = totalIncome;
          _totalExpense = totalExpense;
          _totalInvestment = totalInvestment;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted || loadSeq != _loadSeq) return;
      setState(() {
        _transactions = [];
        _loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to load transactions: $e')),
      );
    }
  }

  static const _filters = [
    'All',
    'Income',
    'Expense',
    'Transfer',
    'Investment'
  ];

  static const _expenseColors = [
    Color(0xFFEF4444),
    Color(0xFFF87171),
    Color(0xFFDC2626),
    Color(0xFFFCA5A5),
    Color(0xFFB91C1C),
    Color(0xFFFF6B6B),
    Color(0xFFE11D48),
    Color(0xFFFB7185),
  ];

  static const _incomeColors = [
    Color(0xFF22C55E),
    Color(0xFF4ADE80),
    Color(0xFF16A34A),
    Color(0xFF86EFAC),
    Color(0xFF15803D),
    Color(0xFF34D399),
    Color(0xFF059669),
    Color(0xFF6EE7B7),
  ];

  static const _defaultColors = [
    Color(0xFF3B82F6),
    Color(0xFF22C55E),
    Color(0xFFF97316),
    Color(0xFF94A3B8),
    Color(0xFFEF4444),
    Color(0xFF8B5CF6),
    Color(0xFFEC4899),
    Color(0xFF14B8A6),
  ];

  List<_SpendCategory> get _categories {
    final typeFilter = _selectedFilter.toLowerCase();
    Map<String, double> catMap;

    if (typeFilter == 'all' || typeFilter == 'expense') {
      catMap = Map.of(_apiExpenseByCategory);
    } else if (typeFilter == 'income') {
      catMap = Map.of(_apiIncomeByCategory);
    } else {
      // For Transfer/Investment, compute from raw transactions
      catMap = <String, double>{};
      for (final tx in _transactions) {
        if (tx.type.toLowerCase() == typeFilter) {
          final cat = tx.category ?? 'Others';
          catMap[cat] = (catMap[cat] ?? 0) + tx.amount;
        }
      }
    }

    // Remove categories with zero or negative net amounts
    catMap.removeWhere((_, v) => v <= 0);
    final colors = typeFilter == 'expense'
        ? _expenseColors
        : typeFilter == 'income'
            ? _incomeColors
            : _defaultColors;
    return catMap.entries.toList().asMap().entries.map((entry) {
      final e = entry.value;
      return _SpendCategory(
        e.key,
        e.value,
        colors[entry.key % colors.length],
      );
    }).toList();
  }

  /// Closing balance after each transaction of the selected bank account.
  /// Walks newest → oldest: the newest row closes at the month-end balance and
  /// each older row closes at the previous row's closing minus its effect.
  Map<String, double> get _closingBalanceByTransactionId {
    final account =
        _bankAccounts.where((a) => a.name == _selectedAccount).firstOrNull;
    final monthEndBalance =
        account == null ? null : _bankBalancesAtMonthEnd[account.id];
    if (account == null || monthEndBalance == null) return const {};

    final balances = <String, double>{};
    var running = monthEndBalance;
    for (final tx in _transactions) {
      final isTo = tx.toAccountId == account.id;
      final isFrom = tx.fromAccountId == account.id;
      if (!isTo && !isFrom) continue;
      balances[tx.id] = running;
      running -= (isTo ? tx.amount : 0) - (isFrom ? tx.amount : 0);
    }
    return balances;
  }

  static final _chargesNotePattern = RegExp(r'^Charges for (\d+)$');

  /// Charge rows (saved with the note "Charges for <baseId>") grouped by the
  /// base transaction they belong to. Only bases present in the loaded list
  /// are included, so a charge whose base is outside the range stays visible.
  Map<String, List<TransactionModel>> get _chargesByBaseId {
    final loadedIds = {for (final tx in _transactions) tx.id};
    final result = <String, List<TransactionModel>>{};
    for (final tx in _transactions) {
      if (tx.type.toLowerCase() != 'expense') continue;
      final baseId =
          _chargesNotePattern.firstMatch(tx.description.trim())?.group(1);
      if (baseId == null || baseId == tx.id || !loadedIds.contains(baseId)) {
        continue;
      }
      result.putIfAbsent(baseId, () => []).add(tx);
    }
    return result;
  }

  List<DayGroup> get _filteredGroups {
    final closingBalances = _closingBalanceByTransactionId;
    final chargesByBaseId = _chargesByBaseId;
    final mergedChargeIds = {
      for (final charges in chargesByBaseId.values)
        for (final charge in charges) charge.id,
    };
    final listOrder = {
      for (var i = 0; i < _transactions.length; i++) _transactions[i].id: i,
    };
    // Group API transactions by day; charges are shown inside their base.
    var filtered =
        _transactions.where((t) => !mergedChargeIds.contains(t.id)).toList();

    // Filter by type
    if (_selectedFilter != 'All') {
      filtered = filtered
          .where((t) => t.type.toLowerCase() == _selectedFilter.toLowerCase())
          .toList();
    }

    // Filter by account (for transfers/investments, also match destination account)
    if (_selectedAccount != 'All') {
      filtered = filtered
          .where((t) =>
              t.accountName == _selectedAccount ||
              (t.type.toLowerCase() == 'transfer' &&
                  t.subCategory == _selectedAccount) ||
              (t.type.toLowerCase() == 'investment' &&
                  t.investmentAccountName == _selectedAccount))
          .toList();
    }

    // Group by day
    final Map<String, List<Transaction>> dayMap = {};
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    for (final tx in filtered) {
      final dateStr = tx.date;
      if (!dayMap.containsKey(dateStr)) {
        dayMap[dateStr] = [];
      }
      final isExpense = tx.type.toLowerCase() == 'expense';
      final isIncome = tx.type.toLowerCase() == 'income';
      final isTransfer = tx.type.toLowerCase() == 'transfer';
      final linkedCharges =
          chargesByBaseId[tx.id] ?? const <TransactionModel>[];
      final chargesTotal =
          linkedCharges.fold<double>(0, (sum, c) => sum + c.amount);
      // The list is newest first, so the earliest row of base + charges
      // carries the balance after the whole payment.
      final latestId = [tx, ...linkedCharges]
          .reduce((a, b) => listOrder[a.id]! <= listOrder[b.id]! ? a : b)
          .id;
      dayMap[dateStr]!.add(Transaction(
        title: tx.description,
        subtitle: [
          tx.category ?? tx.type,
          if (tx.subCategory != null && tx.subCategory!.isNotEmpty)
            tx.subCategory!,
        ].join(' • '),
        amount: tx.amount + chargesTotal,
        type: _mapType(tx.type),
        icon: _iconForCategory(tx.category),
        iconColor: isExpense
            ? Colors.white
            : isIncome
                ? const Color(0xFF6B7280)
                : isTransfer
                    ? const Color(0xFF1E40AF)
                    : const Color(0xFF00695C),
        iconBg: isExpense
            ? const Color(0xFFFEECEC)
            : isIncome
                ? const Color(0xFFE5E7EB)
                : isTransfer
                    ? const Color(0xFFDBEAFE)
                    : const Color(0xFFE0F2F1),
        account: tx.accountName ?? '',
        model: tx,
        closingBalance: closingBalances[latestId],
        charges: chargesTotal,
        chargeModels: linkedCharges,
      ));
    }

    final groups = <DayGroup>[];
    final sortedDates = dayMap.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final dateStr in sortedDates) {
      try {
        final dt = DateTime.parse(dateStr);
        groups.add(DayGroup(
          day: dt.day,
          weekday: weekdays[dt.weekday - 1],
          monthYear: '${dt.month.toString().padLeft(2, '0')}.${dt.year}',
          transactions: dayMap[dateStr]!,
        ));
      } catch (_) {
        // Skip unparseable dates
      }
    }
    return groups;
  }

  TransactionType _mapType(String type) {
    switch (type.toLowerCase()) {
      case 'income':
        return TransactionType.income;
      case 'transfer':
        return TransactionType.transfer;
      case 'investment':
        return TransactionType.investment;
      default:
        return TransactionType.expense;
    }
  }

  IconData _iconForCategory(String? category) {
    switch (category?.toLowerCase()) {
      case 'shopping':
        return Icons.shopping_bag;
      case 'food & drink':
        return Icons.restaurant;
      case 'subscription':
        return Icons.subscriptions;
      case 'education':
        return Icons.school;
      case 'transportation':
        return Icons.directions_car;
      case 'entertainment':
        return Icons.movie;
      case 'health':
        return Icons.favorite;
      default:
        return Icons.receipt_long;
    }
  }

  void _changeMonth(int offset) {
    setState(() {
      _currentDate = DateTime(
        _currentDate.year,
        _currentDate.month + offset,
      );
      _statementCard = null;
      _statementStartDate = null;
      _statementEndDate = null;
      _statementTotalUsed = null;
      _bankBalancesAtMonthEnd = {};
    });
    _loadTransactions();
  }

  Future<void> _showStatementTransactions(
    CreditCardAccount card,
    DateTime statementMonth, {
    bool openCurrentCycle = false,
  }) async {
    final loadSeq = ++_loadSeq;
    setState(() => _loading = true);
    try {
      final statementInfo =
          await DirectSqlService.getCreditCardStatementInfo(card.id);
      final billGenerationDate = statementInfo.billGenerationDate;
      final now = DateTime.now();
      // Today's spends may already belong to the statement closing next month.
      final statement = openCurrentCycle &&
              statementMonth.year == now.year &&
              statementMonth.month == now.month
          ? StatementPeriod.forDate(now, billGenerationDate)
          : StatementPeriod.closingIn(
              statementMonth.year, statementMonth.month, billGenerationDate);
      final statementEndDate = statement.displayEnd;
      final statementStartDate = statement.displayStart;
      // Shared DB connection: run sequentially to avoid queue timeouts.
      final transactions = await DirectSqlService.getAllTransactions(
        DateFormat('MMM').format(statement.closingMonth).toLowerCase(),
        statement.closingMonth.year.toString(),
        accountId: card.id,
        fromDate: statement.startInclusive,
        toDateExclusive: statement.endExclusive,
      );
      final statementCaps = await DirectSqlService.getAllCreditCardCaps(
        creditCardId: card.id,
        referenceDate: statement.startInclusive,
      );
      if (!mounted || loadSeq != _loadSeq) return;
      setState(() {
        _transactions = transactions;
        _creditCardCaps = statementCaps;
        _selectedFilter = 'All';
        _statementCard = card;
        _statementStartDate = statementStartDate;
        _statementEndDate = statementEndDate;
        // Only charges leaving the card count as spend; bill payments and
        // refunds credited to the card (toAccountId == card) are excluded.
        _statementTotalUsed = transactions
            .where((transaction) => transaction.fromAccountId == card.id)
            .fold<double>(
              0,
              (total, transaction) => total + transaction.amount,
            );
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to load statement: $error')),
      );
    }
  }

  Future<void> _selectStatementMonth(CreditCardAccount card) async {
    try {
      final statementInfo =
          await DirectSqlService.getCreditCardStatementInfo(card.id);
      if (!mounted) return;
      final createdMonth = DateTime(
        statementInfo.createdDate.year,
        statementInfo.createdDate.month,
      );
      final currentMonth = DateTime(DateTime.now().year, DateTime.now().month);
      final selectedMonth = await _pickMonthYear(
        initial: _currentDate.isBefore(createdMonth)
            ? createdMonth
            : _currentDate.isAfter(currentMonth)
                ? currentMonth
                : _currentDate,
        first: createdMonth,
        last: currentMonth,
        title: 'Select statement month',
      );
      if (selectedMonth == null || !mounted) return;
      await _showStatementTransactions(card, selectedMonth);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to select statement: $error')),
      );
    }
  }

  Future<DateTime?> _pickMonthYear({
    required DateTime initial,
    required DateTime first,
    required DateTime last,
    required String title,
  }) {
    var year = initial.year;
    var selected = DateTime(initial.year, initial.month);
    final firstMonth = DateTime(first.year, first.month);
    final lastMonth = DateTime(last.year, last.month);
    return showDialog<DateTime>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          bool enabled(int month) {
            final value = DateTime(year, month);
            return !value.isBefore(firstMonth) && !value.isAfter(lastMonth);
          }

          return AlertDialog(
            title: Text(title, style: const TextStyle(fontSize: 16)),
            content: SizedBox(
              width: 300,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        onPressed: year > firstMonth.year
                            ? () => setDialogState(() => year--)
                            : null,
                      ),
                      Text('$year',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700)),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        onPressed: year < lastMonth.year
                            ? () => setDialogState(() => year++)
                            : null,
                      ),
                    ],
                  ),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    childAspectRatio: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    children: List.generate(12, (index) {
                      final month = index + 1;
                      final isSelected =
                          selected.year == year && selected.month == month;
                      return InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: enabled(month)
                            ? () => Navigator.pop(ctx, DateTime(year, month))
                            : null,
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isSelected
                                ? const Color(0xFF1E293B)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            DateFormat('MMM').format(DateTime(year, month)),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: isSelected
                                  ? Colors.white
                                  : enabled(month)
                                      ? const Color(0xFF1E293B)
                                      : Colors.grey.shade400,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _selectAccount(String accountName) async {
    final selectedCard = _creditCardAccounts
        .where((account) => account.name == accountName)
        .firstOrNull;
    setState(() {
      _selectedAccount = accountName;
      _statementCard = null;
      _statementStartDate = null;
      _statementEndDate = null;
      _statementTotalUsed = null;
    });

    if (selectedCard != null && _statementWise) {
      await _showStatementTransactions(selectedCard, _currentDate,
          openCurrentCycle: true);
      return;
    }
    await _loadTransactions();
  }

  Future<void> _setStatementWise(
      CreditCardAccount card, bool statementWise) async {
    if (_statementWise == statementWise) return;
    final endDate = _statementEndDate;
    setState(() {
      _statementWise = statementWise;
      _selectedFilter = 'All';
      if (!statementWise) {
        // Land on the month the statement was closing in.
        if (endDate != null) {
          _currentDate = DateTime(endDate.year, endDate.month);
        }
        _statementCard = null;
        _statementStartDate = null;
        _statementEndDate = null;
        _statementTotalUsed = null;
      }
    });
    if (statementWise) {
      await _showStatementTransactions(card, _currentDate,
          openCurrentCycle: true);
    } else {
      await _loadTransactions();
    }
  }

  String get _formattedMonth {
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return '${months[_currentDate.month - 1]} ${_currentDate.year}';
  }

  String get _topBarDateLabel {
    final startDate = _statementStartDate;
    final endDate = _statementEndDate;
    if (startDate != null && endDate != null) {
      return '${DateFormat('dd MMM yyyy').format(startDate)} - '
          '${DateFormat('dd MMM yyyy').format(endDate)}';
    }
    return _formattedMonth;
  }

  Future<void> _selectTopBarDate() async {
    final card = _statementCard;
    if (card != null) {
      await _selectStatementMonth(card);
      return;
    }

    final picked = await showDatePicker(
      context: context,
      initialDate: _currentDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
      initialDatePickerMode: DatePickerMode.year,
    );
    if (picked != null) {
      setState(() {
        _currentDate = DateTime(picked.year, picked.month);
      });
      await _loadTransactions();
    }
  }

  Future<void> _moveTopBarPeriod(int offset) async {
    final card = _statementCard;
    final endDate = _statementEndDate;
    if (card != null && endDate != null) {
      await _showStatementTransactions(
        card,
        DateTime(endDate.year, endDate.month + offset),
      );
      return;
    }
    _changeMonth(offset);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final totalSpend = _categories.fold<double>(0, (s, c) => s + c.amount);

    return Stack(
      children: [
        SafeArea(
          child: Column(
            children: [
              // ── Header ──
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: _selectTopBarDate,
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.grey.shade200),
                        ),
                        child: Icon(Icons.calendar_month_outlined,
                            size: 18, color: Colors.grey.shade700),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          GestureDetector(
                            onTap: () => _moveTopBarPeriod(-1),
                            child: SizedBox(
                              width: 36,
                              height: 36,
                              child: Icon(Icons.chevron_left,
                                  size: 26, color: Colors.grey.shade700),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              _topBarDateLabel,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: _statementCard == null ? 15 : 13,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF1E293B),
                                height: 1.2,
                              ),
                            ),
                          ),
                          GestureDetector(
                            onTap: () => _moveTopBarPeriod(1),
                            child: SizedBox(
                              width: 36,
                              height: 36,
                              child: Icon(Icons.chevron_right,
                                  size: 26, color: Colors.grey.shade700),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () => _showAccountFilter(context),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: _selectedAccount != 'All'
                              ? const Color(0xFF3B3BF9).withValues(alpha: 0.1)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _selectedAccount != 'All'
                                ? const Color(0xFF3B3BF9)
                                : Colors.grey.shade200,
                          ),
                        ),
                        child: Icon(
                          Icons.filter_list_rounded,
                          size: 18,
                          color: _selectedAccount != 'All'
                              ? const Color(0xFF3B3BF9)
                              : Colors.grey.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // ── Filter Chips ──
              SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: _filters.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, i) {
                    final f = _filters[i];
                    final selected = f == _selectedFilter;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedFilter = f),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 8),
                        decoration: BoxDecoration(
                          color:
                              selected ? const Color(0xFF1E293B) : Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: selected
                                ? const Color(0xFF1E293B)
                                : Colors.grey.shade300,
                          ),
                        ),
                        child: Text(
                          f,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color:
                                selected ? Colors.white : Colors.grey.shade700,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              const SizedBox(height: 20),

              // ── Total Spend + Segmented Bar (Overview style) ──
              if (totalSpend > 0 && _selectedFilter != 'All')
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _selectedFilter == 'Income'
                                  ? 'Total Income'
                                  : _selectedFilter == 'Investment'
                                      ? 'Total Investment'
                                      : 'Total Spend',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: Colors.grey.shade900,
                              ),
                            ),
                            Flexible(
                              child: Wrap(
                                spacing: 12,
                                runSpacing: 6,
                                alignment: WrapAlignment.end,
                                children: _categories.map((c) {
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: c.color,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        c.name,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.grey.shade500,
                                        ),
                                      ),
                                    ],
                                  );
                                }).toList(),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: SizedBox(
                            height: 14,
                            child: Row(
                              children:
                                  _categories.asMap().entries.map((entry) {
                                final i = entry.key;
                                final c = entry.value;
                                return Expanded(
                                  flex: (c.amount * 100 / totalSpend)
                                      .round()
                                      .clamp(1, 100),
                                  child: Container(
                                    margin: EdgeInsets.only(
                                      right: i < _categories.length - 1 ? 2 : 0,
                                    ),
                                    color: c.color,
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Total: ${formatINR(totalSpend, decimals: 0)}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.grey.shade700,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                _categories
                                    .map(
                                        (c) => formatINR(c.amount, decimals: 0))
                                    .join(' · '),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade500,
                                ),
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

              const SizedBox(height: 20),

              // ── Transaction List ──
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refreshTransactions,
                  child: Builder(
                    builder: (context) {
                      final groups = _filteredGroups;
                      final selectedCard = _selectedCreditCard;
                      final showSelectedCardCaps = selectedCard != null &&
                          _creditCardCaps.any(
                              (cap) => cap.creditCardId == selectedCard.id);
                      final overviewCount = _selectedFilter == 'All' ? 1 : 0;
                      final capDetailsCount = showSelectedCardCaps ? 1 : 0;
                      return ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        itemCount:
                            groups.length + overviewCount + capDetailsCount,
                        itemBuilder: (context, index) {
                          if (overviewCount == 1 && index == 0) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 20),
                              child: selectedCard == null
                                  ? _buildOverviewSection()
                                  : _buildCreditCardOverview(selectedCard),
                            );
                          }
                          if (capDetailsCount == 1 && index == overviewCount) {
                            return _buildSelectedCreditCardCaps(selectedCard!);
                          }
                          final groupIndex =
                              index - overviewCount - capDetailsCount;
                          return _buildDayGroupWidget(groups[groupIndex]);
                        },
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_deleting)
          Container(
            color: Colors.black26,
            child: const Center(child: CircularProgressIndicator()),
          ),
      ],
    );
  }

  Widget _buildOverviewSection() {
    return OverviewBarChart(
      income: _totalIncome,
      expense: _totalExpense,
      investment: _totalInvestment,
    );
  }

  Widget _buildCreditCardOverview(CreditCardAccount card) {
    final statementMode = _statementCard?.id == card.id;
    final totalLimit = card.totalLimit;
    final statementSpend = _statementTotalUsed ?? 0;
    final statementEnd = _statementEndDate;
    final today = DateTime.now();
    // An upcoming statement has no billed history yet, so both tiles match.
    final statementIsUpcoming = statementMode &&
        statementEnd != null &&
        statementEnd.isAfter(DateTime(today.year, today.month, today.day));
    final totalUsed =
        statementIsUpcoming ? statementSpend : card.usedAmount.abs();
    final availableCredit =
        (totalLimit - (statementMode ? statementSpend : totalUsed))
            .clamp(0, double.infinity)
            .toDouble();
    final statementCaps =
        _creditCardCaps.where((cap) => cap.creditCardId == card.id).toList();
    // Rewards earned by this card's own transactions in the period on screen:
    // the billing statement, or the calendar month in month-wise mode.
    final cycleTotalRewards = _transactions
        .where((transaction) => transaction.fromAccountId == card.id)
        .fold<double>(0, (total, transaction) => total + transaction.rewards);
    final allTimeRewards = statementCaps.fold<double>(
      0,
      (total, cap) => total + cap.totalRewards,
    );
    final currentMonthBaseRewards =
        statementCaps.where((cap) => cap.isBaseRewardCap).fold<double>(
              0,
              (total, cap) => total + cap.capCurrentAmount,
            );
    final currentMonthMultiplierRewards =
        statementCaps.where((cap) => !cap.isBaseRewardCap).fold<double>(
              0,
              (total, cap) => total + cap.capCurrentAmount,
            );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFDBEAFE),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.credit_card_rounded,
                    color: Color(0xFF2563EB), size: 21),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(card.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700)),
                    Text('Credit card overview',
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade500)),
                  ],
                ),
              ),
              if (_statementWise)
                PopupMenuButton<String>(
                  tooltip: 'Credit card options',
                  onSelected: (value) {
                    if (value == 'statement') {
                      _selectStatementMonth(card);
                    } else if (value == 'redemption') {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => RewardPointRedemptionScreen(
                            initialCreditCardId: card.id,
                          ),
                        ),
                      );
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'statement',
                      child: Row(
                        children: [
                          Icon(Icons.receipt_long_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Select Statement Month'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'redemption',
                      child: Row(
                        children: [
                          Icon(Icons.redeem_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Reward Point Redemption'),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
              segments: const [
                ButtonSegment(value: true, label: Text('Statement wise')),
                ButtonSegment(value: false, label: Text('Month wise')),
              ],
              selected: {_statementWise},
              onSelectionChanged: (value) =>
                  _setStatementWise(card, value.first),
            ),
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final itemWidth = (constraints.maxWidth - 12) / 2;
              return Wrap(
                spacing: 12,
                runSpacing: 14,
                children: [
                  _buildCreditCardMetric('Total limit', totalLimit,
                      const Color(0xFF1E293B), itemWidth),
                  if (statementMode)
                    _buildCreditCardMetric('Statement spend', statementSpend,
                        const Color(0xFFEF4444), itemWidth),
                  _buildCreditCardMetric(
                      statementMode ? 'Statement available' : 'Available',
                      availableCredit,
                      const Color(0xFF16A34A),
                      itemWidth),
                  _buildCreditCardMetric('Total used', totalUsed,
                      const Color(0xFF0F766E), itemWidth),
                  _buildCreditCardMetric('Total rewards', allTimeRewards,
                      const Color(0xFF7C3AED), itemWidth,
                      isCurrency: false),
                  _buildCreditCardMetric(
                      statementMode
                          ? 'Statement total rewards'
                          : 'Monthly total rewards',
                      cycleTotalRewards,
                      const Color(0xFF2563EB),
                      itemWidth,
                      isCurrency: false),
                  _buildCreditCardMetric(
                      'Statement base rewards',
                      currentMonthBaseRewards,
                      const Color(0xFF16A34A),
                      itemWidth,
                      isCurrency: false),
                  _buildCreditCardMetric(
                      'Statement multiplier rewards',
                      currentMonthMultiplierRewards,
                      const Color(0xFFF59E0B),
                      itemWidth,
                      isCurrency: false),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCreditCardMetric(
    String label,
    double amount,
    Color color,
    double width, {
    bool isCurrency = true,
  }) {
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
          const SizedBox(height: 3),
          Text(
            isCurrency
                ? formatINR(amount, decimals: 0)
                : amount.toStringAsFixed(0),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 15, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }

  CreditCardAccount? get _selectedCreditCard => _creditCardAccounts
      .where((account) => account.name == _selectedAccount)
      .firstOrNull;

  Widget _buildSelectedCreditCardCaps(CreditCardAccount card) {
    final caps =
        _creditCardCaps.where((cap) => cap.creditCardId == card.id).toList();
    if (caps.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Cap Details - ${card.name}',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          CreditCardCapCarousel(caps: caps),
        ],
      ),
    );
  }

  // Account filter lists built from API data
  List<Map<String, String>> get _bankAccountOptions => _bankAccounts.isNotEmpty
      ? _bankAccounts.map((a) => {'name': a.name, 'number': ''}).toList()
      : [
          {'name': 'Chase Bank', 'number': '••6789'},
          {'name': 'Bank of America', 'number': '••3421'},
        ];

  List<Map<String, String>> get _creditCardOptions => _creditCardAccounts
          .isNotEmpty
      ? _creditCardAccounts.map((a) => {'name': a.name, 'number': ''}).toList()
      : [
          {'name': 'Visa', 'number': '••4521'},
          {'name': 'Mastercard', 'number': '••8832'},
        ];

  void _showAccountFilter(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Filter by Account',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  if (_selectedAccount != 'All')
                    GestureDetector(
                      onTap: () {
                        Navigator.pop(ctx);
                        _selectAccount('All');
                      },
                      child: const Text(
                        'Clear',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF3B3BF9),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              // Bank Accounts section
              Text(
                'BANK ACCOUNTS',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade500,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 8),
              ..._bankAccountOptions.map((a) => _buildAccountOption(
                    ctx,
                    a['name']!,
                    a['number']!,
                    Icons.account_balance_outlined,
                  )),
              const SizedBox(height: 16),
              // Credit Cards section
              Text(
                'CREDIT CARDS',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade500,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 8),
              ..._creditCardOptions.map((a) => _buildAccountOption(
                    ctx,
                    a['name']!,
                    a['number']!,
                    Icons.credit_card,
                  )),
            ],
          ),
        );
      },
    );
  }

  Widget _buildAccountOption(
      BuildContext ctx, String name, String number, IconData icon) {
    final label = number.isNotEmpty ? '$name $number' : name;
    final selected = _selectedAccount == label;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF3B3BF9).withValues(alpha: 0.1)
              : const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon,
            size: 20,
            color: selected ? const Color(0xFF3B3BF9) : Colors.grey.shade600),
      ),
      title: Text(
        name,
        style: TextStyle(
          fontSize: 14,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? const Color(0xFF3B3BF9) : const Color(0xFF1E293B),
        ),
      ),
      subtitle: Text(
        number,
        style: TextStyle(
          fontSize: 12,
          color: Colors.grey.shade500,
        ),
      ),
      trailing: selected
          ? const Icon(Icons.check_circle, color: Color(0xFF3B3BF9), size: 22)
          : Icon(Icons.circle_outlined, color: Colors.grey.shade300, size: 22),
      onTap: () async {
        Navigator.pop(ctx);
        await _selectAccount(label);
      },
    );
  }

  Widget _buildDayGroupWidget(DayGroup group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              '${group.day}',
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1E293B),
                height: 1,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${group.weekday}  ${group.monthYear}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w400,
                color: Colors.grey.shade500,
                height: 1,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                height: 1,
                color: Colors.grey.shade200,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...group.transactions.map((t) => _buildTransactionTile(t)),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildTransactionTile(Transaction t) {
    String amountStr;
    Color amountColor;
    switch (t.type) {
      case TransactionType.expense:
        amountStr = t.amount < 0
            ? '-${formatINR(t.amount.abs())}'
            : formatINR(t.amount.abs());
        amountColor = const Color(0xFFEF4444);
        break;
      case TransactionType.income:
        amountStr = formatINR(t.amount.abs());
        amountColor = const Color(0xFF22C55E);
        break;
      case TransactionType.transfer:
        amountStr = formatINR(t.amount.abs());
        amountColor = const Color(0xFF3B82F6);
        break;
      case TransactionType.investment:
        amountStr = formatINR(t.amount.abs());
        amountColor = const Color(0xFF6366F1);
        break;
    }

    return InkWell(
      onTap: t.model == null
          ? null
          : () => _showTransactionDetails(t.model!, charges: t.charges),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            // Icon / Avatar
            if (t.avatarUrl != null)
              CircleAvatar(
                radius: 20,
                backgroundImage: NetworkImage(t.avatarUrl!),
              )
            else
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: t.iconBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(t.icon, size: 20, color: t.iconColor),
              ),
            const SizedBox(width: 12),
            // Title + Subtitle
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Shows two lines; longer descriptions scroll vertically.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 14 * 1.3 * 2),
                    child: SingleChildScrollView(
                      child: Text(
                        t.title,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1E293B),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    t.subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade500,
                    ),
                  ),
                  if (t.charges > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Incl. ${formatINR(t.charges)} charges',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                  ],
                  if ((t.model?.rewards ?? 0) > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      '${t.model!.rewards.toStringAsFixed(0)} reward points${t.model!.rewardsName.isEmpty ? '' : ' (${t.model!.rewardsName})'}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF7C3AED),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Amount + Type
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amountStr,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: amountColor,
                  ),
                ),
                if (t.closingBalance != null) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEEF2FF),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'Bal: ${t.closingBalance! < 0 ? '-' : ''}${formatINR(t.closingBalance!.abs())}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF3B3BF9),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 2),
                Text(
                  t.typeLabel,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 4),
            // Actions popup
            if (t.model != null)
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert,
                    size: 20, color: Colors.grey.shade400),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                itemBuilder: (_) => [
                  const PopupMenuItem(
                      value: 'edit',
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined,
                              size: 18, color: Color(0xFF3B3BF9)),
                          SizedBox(width: 8),
                          Text('Edit'),
                        ],
                      )),
                  const PopupMenuItem(
                      value: 'copy',
                      child: Row(
                        children: [
                          Icon(Icons.copy_outlined,
                              size: 18, color: Color(0xFF6B7280)),
                          SizedBox(width: 8),
                          Text('Copy as New'),
                        ],
                      )),
                  const PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete_outline,
                              size: 18, color: Color(0xFFEF4444)),
                          SizedBox(width: 8),
                          Text('Delete',
                              style: TextStyle(color: Color(0xFFEF4444))),
                        ],
                      )),
                ],
                onSelected: (action) {
                  switch (action) {
                    case 'edit':
                      _showEditDialog(t.model!);
                      break;
                    case 'copy':
                      _copyTransaction(t.model!);
                      break;
                    case 'delete':
                      _deleteTransaction(t.model!,
                          linkedCharges: t.chargeModels);
                      break;
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showTransactionDetails(TransactionModel tx,
      {double charges = 0}) async {
    String? mccDetails;
    if (tx.mccCodeId?.isNotEmpty ?? false) {
      try {
        final mccCodes = await DirectSqlService.getAllMCCCodes();
        final matchingCode = mccCodes.where(
          (code) => code['id']?.toString() == tx.mccCodeId,
        );
        if (matchingCode.isNotEmpty) {
          final mccCode = matchingCode.first;
          mccDetails = '${mccCode['mcc_code']} - ${mccCode['name']}';
        }
      } catch (_) {
        mccDetails = null;
      }
    }

    if (!mounted) {
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.62,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD1D5DB),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                tx.description.isEmpty ? 'Transaction details' : tx.description,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                [tx.date, if (tx.time != null) tx.time!].join(' at '),
                style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
              ),
              const SizedBox(height: 20),
              _buildTransactionDetailRow(
                  'Amount', formatINR((tx.amount + charges).abs())),
              if (charges > 0) ...[
                _buildTransactionDetailRow(
                    'Base amount', formatINR(tx.amount.abs())),
                _buildTransactionDetailRow('Charges', formatINR(charges)),
              ],
              _buildTransactionDetailRow('Type', tx.type),
              _buildTransactionDetailRow(
                  'Category', tx.category ?? 'Uncategorized'),
              if (tx.subCategory != null && tx.subCategory!.isNotEmpty)
                _buildTransactionDetailRow('Subcategory', tx.subCategory!),
              if (mccDetails != null || (tx.mccCodeId?.isNotEmpty ?? false))
                _buildTransactionDetailRow(
                  'MCC Code',
                  mccDetails ?? 'MCC ID: ${tx.mccCodeId}',
                ),
              const SizedBox(height: 20),
              const Text('Account details',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              _buildTransactionDetailRow(
                  'Account', tx.accountName ?? 'Not specified'),
              if (tx.accountId != null && tx.accountId!.isNotEmpty)
                _buildTransactionDetailRow('Account ID', tx.accountId!),
              if (tx.type.toLowerCase() == 'transfer' &&
                  tx.subCategory != null &&
                  tx.subCategory!.isNotEmpty)
                _buildTransactionDetailRow('To account', tx.subCategory!),
              if (tx.investmentAccountName != null &&
                  tx.investmentAccountName!.isNotEmpty)
                _buildTransactionDetailRow(
                    'Investment account', tx.investmentAccountName!),
              const SizedBox(height: 20),
              const Text('Rewards',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              _buildTransactionDetailRow(
                  'Reward points', tx.rewards.toStringAsFixed(0)),
              const SizedBox(height: 20),
              const Text('Splitwise',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              if (tx.splitwiseDetails == null || tx.splitwiseDetails!.isEmpty)
                Text('No Splitwise details',
                    style: TextStyle(fontSize: 14, color: Colors.grey.shade500))
              else
                ...tx.splitwiseDetails!.map((detail) {
                  final splitwiseDetail =
                      Map<String, dynamic>.from(detail as Map);
                  final amount =
                      _toDetailDouble(splitwiseDetail['splitedAmount']);
                  final settled = splitwiseDetail['isSettled'] == true;
                  return _buildTransactionDetailRow(
                    splitwiseDetail['friendName']?.toString() ??
                        'Splitwise member',
                    '${formatINR(amount)} ${settled ? 'settled' : 'pending'}',
                  );
                }),
            ],
          ),
        ),
      ),
    );
  }

  double _toDetailDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  Widget _buildTransactionDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(fontSize: 14, color: Colors.grey.shade600)),
          ),
          const SizedBox(width: 16),
          Flexible(
            child: Text(value,
                textAlign: TextAlign.end,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteTransaction(
    TransactionModel tx, {
    List<TransactionModel> linkedCharges = const [],
  }) async {
    final chargesTotal =
        linkedCharges.fold<double>(0, (sum, c) => sum + c.amount);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Transaction'),
        content: Text(linkedCharges.isEmpty
            ? 'Delete "${tx.description}"?'
            : 'Delete "${tx.description}" and its '
                '${formatINR(chargesTotal)} charges?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style:
                TextButton.styleFrom(foregroundColor: const Color(0xFFEF4444)),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      setState(() => _deleting = true);
      try {
        // Charges are folded into the base row, so remove them together;
        // otherwise they would reappear as standalone rows.
        final deleteIds = [tx.id, ...linkedCharges.map((c) => c.id)];
        for (final id in deleteIds) {
          await DirectSqlService.deleteTransaction(id);
        }
        final month = DateFormat('MMM').format(_currentDate).toLowerCase();
        final year = _currentDate.year.toString();
        for (final id in deleteIds) {
          AppDataCache().removeTransaction(month, year, id);
        }
        if (mounted) {
          setState(() {
            _transactions.removeWhere((t) => deleteIds.contains(t.id));
            _deleting = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Transaction deleted')),
          );
        }
      } catch (e) {
        if (mounted) {
          setState(() => _deleting = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Delete failed: $e')),
          );
        }
      }
    }
  }

  void _copyTransaction(TransactionModel tx) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AddTransactionScreen(prefill: tx),
      ),
    ).then((result) {
      if (result == true) _refreshTransactions();
    });
  }

  void _showEditDialog(TransactionModel tx) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AddTransactionScreen(prefill: tx, isEdit: true),
      ),
    ).then((result) {
      if (result == true) _refreshTransactions();
    });
  }

  Future<void> _refreshTransactions() async {
    AppDataCache()
      ..invalidateAllTransactionCaches()
      ..invalidateAccountsCache();

    // A statement spans two calendar months; reload it by its own range.
    final card = _statementCard;
    final endDate = _statementEndDate;
    if (card != null && endDate != null) {
      await _showStatementTransactions(
          card, DateTime(endDate.year, endDate.month));
      return;
    }
    await _loadTransactions();
  }
}

class CreditCardStatementTransactionsScreen extends StatefulWidget {
  const CreditCardStatementTransactionsScreen({
    super.key,
    required this.card,
    required this.referenceDate,
  });

  final CreditCardAccount card;
  final DateTime referenceDate;

  @override
  State<CreditCardStatementTransactionsScreen> createState() =>
      _CreditCardStatementTransactionsScreenState();
}

class _CreditCardStatementTransactionsScreenState
    extends State<CreditCardStatementTransactionsScreen> {
  late Future<List<TransactionModel>> _statementTransactions;

  @override
  void initState() {
    super.initState();
    _statementTransactions = _loadStatementTransactions();
  }

  Future<void> _refresh() async {
    setState(() {
      _statementTransactions = _loadStatementTransactions();
    });
    await _statementTransactions;
  }

  Future<List<TransactionModel>> _loadStatementTransactions() {
    return DirectSqlService.getAllTransactions(
      DateFormat('MMM').format(widget.referenceDate).toLowerCase(),
      widget.referenceDate.year.toString(),
      accountId: widget.card.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.card.name} Statement')),
      body: FutureBuilder<List<TransactionModel>>(
        future: _statementTransactions,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Unable to load statement: ${snapshot.error}'),
              ),
            );
          }

          final transactions = snapshot.data ?? const <TransactionModel>[];
          if (transactions.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 240),
                  Center(
                      child: Text('No transactions in this statement period')),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: transactions.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) =>
                  _buildStatementTransaction(transactions[index]),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatementTransaction(TransactionModel transaction) {
    final hasRewards = transaction.rewards > 0;
    final rewardLabel = transaction.rewardsName.isEmpty
        ? '${transaction.rewards.toStringAsFixed(0)} reward points'
        : '${transaction.rewards.toStringAsFixed(0)} reward points (${transaction.rewardsName})';

    return Card(
      child: ListTile(
        leading: const CircleAvatar(
          child: Icon(Icons.credit_card_outlined),
        ),
        title: Text(
          transaction.description.isEmpty
              ? 'Card transaction'
              : transaction.description,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text([transaction.date, transaction.category ?? 'Uncategorized']
                .join(' - ')),
            if (hasRewards) ...[
              const SizedBox(height: 4),
              Text(
                rewardLabel,
                style: const TextStyle(
                  color: Color(0xFF7C3AED),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
        trailing: Text(
          formatINR(transaction.amount.abs()),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

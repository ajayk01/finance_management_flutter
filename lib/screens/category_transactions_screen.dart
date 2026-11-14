import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';

/// Lists a month's transactions of one kind (expense, income or investment)
/// grouped by category and sub category.
class CategoryTransactionsScreen extends StatefulWidget {
  const CategoryTransactionsScreen({
    super.key,
    required this.year,
    required this.month,
    required this.type,
    this.category,
    this.subCategory,
  });

  final int year;
  final int month;

  /// One of 'expense', 'income' or 'investment'.
  final String type;

  /// When set, only this category (and sub category, if set) is listed.
  final String? category;
  final String? subCategory;

  @override
  State<CategoryTransactionsScreen> createState() =>
      _CategoryTransactionsScreenState();
}

class _CategoryTransactionsScreenState
    extends State<CategoryTransactionsScreen> {
  bool _loading = true;
  String? _error;
  List<TransactionModel> _transactions = const [];
  String? _selectedCategory;
  String? _selectedSubCategory;

  bool get _isInvestment => widget.type == 'investment';

  @override
  void initState() {
    super.initState();
    _selectedCategory = widget.category;
    _selectedSubCategory = widget.subCategory;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final month = DateFormat('MMM')
          .format(DateTime(widget.year, widget.month))
          .toLowerCase();
      final all = await DirectSqlService.getAllTransactions(
        month,
        widget.year.toString(),
      );
      if (!mounted) return;
      setState(() {
        _transactions = all.where((tx) => tx.type == widget.type).toList();
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  String _categoryOf(TransactionModel tx) => _isInvestment
      ? (tx.investmentAccountName ?? 'Uncategorized')
      : (tx.category ?? 'Uncategorized');

  String _subCategoryOf(TransactionModel tx) =>
      _isInvestment ? '' : (tx.subCategory ?? 'Uncategorized');

  // Expense pie amounts exclude unsettled Splitwise shares, so do the same here.
  double _netAmount(TransactionModel tx) {
    if (tx.type != 'expense') return tx.amount;
    final unsettled = (tx.splitwiseDetails ?? const []).fold<double>(0,
        (sum, detail) {
      if (detail is! Map || detail['isSettled'] == true) return sum;
      return sum + (double.tryParse('${detail['splitedAmount']}') ?? 0);
    });
    return tx.amount - unsettled;
  }

  double _sum(Iterable<TransactionModel> list) =>
      list.fold(0, (sum, tx) => sum + _netAmount(tx));

  String get _title {
    final label = switch (widget.type) {
      'income' => 'Income',
      'investment' => 'Investments',
      _ => 'Expenses',
    };
    final monthLabel =
        DateFormat('MMM yyyy').format(DateTime(widget.year, widget.month));
    return '$label · $monthLabel';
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
        title: Text(
          _title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B),
          ),
        ),
        centerTitle: true,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Failed to load: $_error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              TextButton(onPressed: _load, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }

    final grouped = <String, Map<String, List<TransactionModel>>>{};
    for (final tx in _transactions) {
      final category = _categoryOf(tx);
      final subCategory = _subCategoryOf(tx);
      if (_selectedCategory != null && category != _selectedCategory) continue;
      if (_selectedSubCategory != null &&
          subCategory != _selectedSubCategory) {
        continue;
      }
      grouped
          .putIfAbsent(category, () => {})
          .putIfAbsent(subCategory, () => [])
          .add(tx);
    }

    final categories = grouped.entries
        .map((entry) => (
              name: entry.key,
              total: _sum(entry.value.values.expand((list) => list)),
              subs: entry.value,
            ))
        .where((category) => category.total != 0)
        .toList()
      ..sort((a, b) => b.total.compareTo(a.total));

    return Column(
      children: [
        _buildFilters(),
        Expanded(
          child: categories.isEmpty
              ? const Center(
                  child: Text('No transactions for this selection.'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    for (final category in categories) ...[
                      _buildCategoryCard(
                          category.name, category.total, category.subs),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  List<String> get _categoryOptions =>
      _transactions.map(_categoryOf).toSet().toList()..sort();

  List<String> get _subCategoryOptions => _transactions
      .where((tx) =>
          _selectedCategory == null || _categoryOf(tx) == _selectedCategory)
      .map(_subCategoryOf)
      .toSet()
      .toList()
    ..sort();

  Widget _buildFilters() {
    final categories = _categoryOptions;
    final subCategories = _subCategoryOptions;
    final hasFilter = _selectedCategory != null || _selectedSubCategory != null;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: _filterDropdown(
              allLabel: _isInvestment ? 'accounts' : 'categories',
              value: _selectedCategory,
              options: categories,
              onChanged: (value) => setState(() {
                _selectedCategory = value;
                _selectedSubCategory = null;
              }),
            ),
          ),
          if (!_isInvestment) ...[
            const SizedBox(width: 10),
            Expanded(
              child: _filterDropdown(
                allLabel: 'sub categories',
                value: _selectedSubCategory,
                options: subCategories,
                onChanged: (value) =>
                    setState(() => _selectedSubCategory = value),
              ),
            ),
          ],
          if (hasFilter)
            IconButton(
              tooltip: 'Clear filters',
              icon: const Icon(Icons.filter_alt_off_outlined, size: 20),
              onPressed: () => setState(() {
                _selectedCategory = null;
                _selectedSubCategory = null;
              }),
            ),
        ],
      ),
    );
  }

  Widget _filterDropdown({
    required String allLabel,
    required String? value,
    required List<String> options,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F5F8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          isExpanded: true,
          value: options.contains(value) ? value : null,
          style: const TextStyle(fontSize: 13, color: Color(0xFF1E293B)),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Text('All $allLabel'),
            ),
            for (final option in options)
              DropdownMenuItem<String?>(
                value: option,
                child: Text(option, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildCategoryCard(
    String name,
    double total,
    Map<String, List<TransactionModel>> subs,
  ) {
    final subList = subs.entries
        .map((entry) =>
            (name: entry.key, txs: entry.value, total: _sum(entry.value)))
        .where((sub) => sub.total != 0)
        .toList()
      ..sort((a, b) => b.total.compareTo(a.total));

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        color: Colors.white,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              color: const Color(0xFF1E293B),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    formatINR(total),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            for (final sub in subList) ...[
              if (sub.name.isNotEmpty)
                Container(
                  color: const Color(0xFFE0E7FF),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.subdirectory_arrow_right,
                          size: 16, color: Color(0xFF3B3BF9)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          sub.name,
                          style: const TextStyle(
                            color: Color(0xFF3730A3),
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        formatINR(sub.total),
                        style: const TextStyle(
                          color: Color(0xFF3730A3),
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ..._buildTransactionRows(sub.txs),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _buildTransactionRows(List<TransactionModel> txs) {
    final sorted = [...txs]..sort((a, b) =>
        '${b.date} ${b.time ?? ''}'.compareTo('${a.date} ${a.time ?? ''}'));
    return [
      for (final tx in sorted)
        Container(
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFFE5E7EB))),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tx.description.isEmpty
                          ? '(no description)'
                          : tx.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [tx.date, if (tx.time != null) tx.time!].join('  '),
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade500),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatINR(_netAmount(tx)),
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  if ((_netAmount(tx) - tx.amount).abs() > 0.005)
                    Text(
                      'of ${formatINR(tx.amount)}',
                      style:
                          TextStyle(fontSize: 11, color: Colors.grey.shade500),
                    ),
                ],
              ),
            ],
          ),
        ),
    ];
  }
}

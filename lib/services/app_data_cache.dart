import 'package:finance_app/services/direct_sql_service.dart';
import 'package:flutter/foundation.dart' hide Category;
import '../models/models.dart';
import 'splitwise_route_service.dart';

/// Centralized in-memory cache for shared data (accounts, categories, etc.).
/// Singleton — use `AppDataCache()` to access.
class AppDataCache {
  static final AppDataCache _instance = AppDataCache._internal();
  factory AppDataCache() => _instance;
  AppDataCache._internal();

  SplitwiseRouteService get _splitwiseRouteService => SplitwiseRouteService();

  // ─── Cached data ──────────────────────────────────────────
  List<BankAccount> _bankAccounts = [];
  List<CreditCardAccount> _creditCardAccounts = [];
  List<InvestmentAccount> _investmentAccounts = [];
  List<Category> _categories = [];
  List<CreditCardCap> _creditCardCaps = [];
  List<SplitwiseGroup> _splitwiseGroups = [];

  bool _accountsLoaded = false;
  bool _categoriesLoaded = false;
  bool _capsLoaded = false;
  bool _groupsLoaded = false;

  // ─── Transaction cache (keyed by "month-year") ────────────
  final Map<String, List<TransactionModel>> _transactionsCache = {};
  final Map<String, Map<String, double>> _expenseByCategoryCache = {};
  final Map<String, Map<String, double>> _incomeByCategoryCache = {};
  final Map<String, Map<String, double>> _monthlyExpenseByCategoryCache = {};
  final Map<String, Map<String, double>> _monthlyIncomeByCategoryCache = {};
  final Map<String, double> _totalIncomeCache = {};
  final Map<String, double> _totalExpenseCache = {};
  final Map<String, double> _totalInvestmentCache = {};

  // ─── Getters ──────────────────────────────────────────────

  List<BankAccount> get bankAccounts => _bankAccounts;
  List<BankAccount> get activeBankAccounts =>
      _bankAccounts.where((a) => a.isActive).toList();

  List<CreditCardAccount> get creditCardAccounts => _creditCardAccounts;
  List<CreditCardAccount> get activeCreditCardAccounts =>
      _creditCardAccounts.where((a) => a.isActive).toList();

  List<InvestmentAccount> get investmentAccounts => _investmentAccounts;
  List<InvestmentAccount> get activeInvestmentAccounts =>
      _investmentAccounts.where((a) => a.isActive).toList();

  List<Category> get categories => _categories;
  List<CreditCardCap> get creditCardCaps => _creditCardCaps;
  List<SplitwiseGroup> get splitwiseGroups => _splitwiseGroups;
  bool get hasAccountsSnapshot =>
      _bankAccounts.isNotEmpty ||
      _creditCardAccounts.isNotEmpty ||
      _investmentAccounts.isNotEmpty;

  // ─── Transaction cache getters/setters ────────────────────

  String _txKey(String month, String year) => '$month-$year';

  bool hasTransactionCache(String month, String year) =>
      _transactionsCache.containsKey(_txKey(month, year));

  List<TransactionModel>? getCachedTransactions(String month, String year) =>
      _transactionsCache[_txKey(month, year)];

  Map<String, double>? getCachedExpenseByCategory(String month, String year) =>
      _expenseByCategoryCache[_txKey(month, year)];

  Map<String, double>? getCachedIncomeByCategory(String month, String year) =>
      _incomeByCategoryCache[_txKey(month, year)];

  void updateTransactionCache({
    required String month,
    required String year,
    required List<TransactionModel> transactions,
    required Map<String, double> expenseByCategory,
    required Map<String, double> incomeByCategory,
  }) {
    final key = _txKey(month, year);
    _transactionsCache[key] = transactions;
    _expenseByCategoryCache[key] = expenseByCategory;
    _incomeByCategoryCache[key] = incomeByCategory;
  }

  bool hasMonthlySummaryCache(String month, String year) {
    final key = _txKey(month, year);
    return _monthlyExpenseByCategoryCache.containsKey(key) ||
        _monthlyIncomeByCategoryCache.containsKey(key) ||
        _totalIncomeCache.containsKey(key) ||
        _totalExpenseCache.containsKey(key) ||
        _totalInvestmentCache.containsKey(key);
  }

  Map<String, double>? getCachedMonthlyExpenseByCategory(
    String month,
    String year,
  ) =>
      _monthlyExpenseByCategoryCache[_txKey(month, year)];

  Map<String, double>? getCachedMonthlyIncomeByCategory(
    String month,
    String year,
  ) =>
      _monthlyIncomeByCategoryCache[_txKey(month, year)];

  double? getCachedTotalIncome(String month, String year) =>
      _totalIncomeCache[_txKey(month, year)];

  double? getCachedTotalExpense(String month, String year) =>
      _totalExpenseCache[_txKey(month, year)];

  double? getCachedTotalInvestment(String month, String year) =>
      _totalInvestmentCache[_txKey(month, year)];

  void updateMonthlySummaryCache({
    required String month,
    required String year,
    required Map<String, double> expenseByCategory,
    required Map<String, double> incomeByCategory,
    required double totalIncome,
    required double totalExpense,
    required double totalInvestment,
  }) {
    final key = _txKey(month, year);
    _monthlyExpenseByCategoryCache[key] = Map.of(expenseByCategory);
    _monthlyIncomeByCategoryCache[key] = Map.of(incomeByCategory);
    _totalIncomeCache[key] = totalIncome;
    _totalExpenseCache[key] = totalExpense;
    _totalInvestmentCache[key] = totalInvestment;
  }

  void removeTransaction(String month, String year, String txId) {
    final key = _txKey(month, year);
    _transactionsCache[key]?.removeWhere((t) => t.id == txId);
  }

  void invalidateAllTransactionCaches() {
    _transactionsCache.clear();
    _expenseByCategoryCache.clear();
    _incomeByCategoryCache.clear();
    _monthlyExpenseByCategoryCache.clear();
    _monthlyIncomeByCategoryCache.clear();
    _totalIncomeCache.clear();
    _totalExpenseCache.clear();
    _totalInvestmentCache.clear();
  }

  // ─── Invalidate specific caches ───────────────────────────

  void invalidateAccountsCache() {
    _bankAccounts = [];
    _creditCardAccounts = [];
    _investmentAccounts = [];
    _accountsLoaded = false;
  }

  // ─── Direct setters for cache ────────────────────────────

  void setCreditCardCaps(List<CreditCardCap> caps) {
    _creditCardCaps = caps;
    _capsLoaded = true;
  }

  void updateAccountsFromModels({
    required List<BankAccount> bankAccounts,
    required List<CreditCardAccount> creditCardAccounts,
    required List<InvestmentAccount> investmentAccounts,
  }) {
    _bankAccounts = List.of(bankAccounts);
    _creditCardAccounts = List.of(creditCardAccounts);
    _investmentAccounts = List.of(investmentAccounts);
    _accountsLoaded = true;
  }

  // ─── Load from cache (SharedPreferences) ──────────────────

  Future<void> loadFromLocal() async {
    // Only fetch data that hasn't been loaded yet
    await Future.wait([
      if (!_accountsLoaded) refreshAccounts(),
      if (!_categoriesLoaded) refreshCategories(),
      if (!_capsLoaded) refreshCaps(),
    ]);
  }

  // ─── Fetch fresh from API ─────────────────────────────────

  Future<void> refreshAccounts() async {
    try {
      final data = await DirectSqlService.getAllActiveAccounts();
      updateAccountsFromModels(
        bankAccounts: data.bankAccounts,
        creditCardAccounts: data.creditCardAccounts,
        investmentAccounts: data.investmentAccounts,
      );
    } catch (e) {
      debugPrint('[AppDataCache] refreshAccounts failed: $e');
    }
  }

  Future<void> refreshCategories() async {
    try {
      final categories = await DirectSqlService.getAllCategoriesAndSubCategories(
        type: 'all',
      );
      _categories = categories;
      _categoriesLoaded = true;
    } catch (e) {
      debugPrint('[AppDataCache] refreshCategories failed: $e');
    }
  }

  Future<void> refreshCaps() async {
    try {
      final creditCardCaps = await DirectSqlService.getAllCreditCardCaps();
      _creditCardCaps = creditCardCaps;
      _capsLoaded = true;
    } catch (e) {
      debugPrint('[AppDataCache] refreshCaps failed: $e');
    }
  }

  /// Loads Splitwise groups. Unlike the other refreshers this rethrows, so a
  /// Splitwise failure reaches the caller instead of leaving stale groups.
  Future<void> refreshGroups({Future<void> Function()? reauthenticate}) async {
    try {
      final groups = await _splitwiseRouteService.getGroupsWithMembers(
        reauthenticate: reauthenticate,
      );
      _splitwiseGroups = groups;
      _groupsLoaded = true;
    } catch (e) {
      _splitwiseGroups = [];
      _groupsLoaded = false;
      debugPrint('[AppDataCache] refreshGroups failed: $e');
      rethrow;
    }
  }

  Future<void> ensureGroups({Future<void> Function()? reauthenticate}) async {
    if (!_groupsLoaded) await refreshGroups(reauthenticate: reauthenticate);
  }

  // ─── Ensure loaded (load from cache if not yet loaded) ────

  Future<void> ensureAccounts() async {
    if (!_accountsLoaded) await refreshAccounts();
  }

  Future<void> ensureCategories() async {
    if (!_categoriesLoaded) await refreshCategories();
  }

  // ─── In-memory session / auth ─────────────────────────────

  String? _sessionCookie;

  String? getSessionCookie() => _sessionCookie;
  void saveSessionCookie(String cookie) => _sessionCookie = cookie;
  void clearSessionCookie() => _sessionCookie = null;

  /// Clear all cached data (e.g. on logout)
  void clear() {
    invalidateAccountsCache();
    invalidateAllTransactionCaches();
    _categories = [];
    _creditCardCaps = [];
    _splitwiseGroups = [];
    _categoriesLoaded = false;
    _capsLoaded = false;
    _groupsLoaded = false;
  }
}

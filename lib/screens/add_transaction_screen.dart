import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/models.dart';
import '../services/app_data_cache.dart';
import '../services/direct_expense_service.dart';
import '../services/direct_sql_service.dart';
import '../services/splitwise_config.dart';
import '../services/splitwise_session_service.dart';
import '../utils/currency_formatter.dart';
import 'mcc_location_screen.dart';

class AddTransactionScreen extends StatefulWidget {
  final TransactionModel? prefill;
  final bool isEdit;
  final bool fromNotification;
  final bool fromUnaudited;
  final Set<String> lockFields;
  const AddTransactionScreen(
      {super.key,
      this.prefill,
      this.isEdit = false,
      this.fromNotification = false,
      this.fromUnaudited = false,
      this.lockFields = const {}});

  @override
  State<AddTransactionScreen> createState() => _AddTransactionScreenState();
}

class _AddTransactionScreenState extends State<AddTransactionScreen> {
  final _formKey = GlobalKey<FormState>();
  int _selectedType = 0; // 0=Income, 1=Expense, 2=Transfer, 3=Investment
  String _selectedCategory = '';
  String _selectedSubCategory = '';
  String _selectedAccount = '';
  DateTime _selectedDate = DateTime.now();
  TimeOfDay _selectedTime = TimeOfDay.now();
  final TextEditingController _amountController =
      TextEditingController(text: '');
  final TextEditingController _chargesController =
      TextEditingController(text: '');
  final TextEditingController _descController = TextEditingController();
  // PF contribution (employee + employer) saved alongside a new salary.
  final TextEditingController _pfController = TextEditingController();
  double _previousCharges = 0; // Track previous charges for auto-adjustment
  bool _showSplitwise = false;
  String _selectedGroup = '';
  final List<String> _selectedPeople = [];
  String _splitType = 'Equal';
  final Map<String, TextEditingController> _customAmountControllers = {};

  /// Shares per member id for the 'Shares' split type; absent means 1.
  final Map<String, int> _shareCounts = {};
  String? _accountError;
  String? _categoryError;
  String? _subCategoryError;
  String _selectedFromAccount = '';
  String _selectedToAccount = '';
  String _selectedCreditCardCapId = '';
  // Legacy MCC of the transaction being edited; kept only so saving a
  // transaction that has no location yet doesn't drop its MCC.
  String _selectedMccCodeId = '';
  String _selectedMccLocationId = '';
  String? _fromAccountError;
  String? _toAccountError;

  bool _loading = true;
  bool _submitting = false;
  bool _loadingSplitwise = false;
  List<Category> _apiCategories = [];
  List<BankAccount> _bankAccounts = [];
  List<CreditCardAccount> _creditCards = [];
  List<InvestmentAccount> _investmentAccounts = [];
  List<CreditCardCap> _creditCardCaps = [];
  List<Map<String, dynamic>> _mccLocations = [];
  List<SplitwiseGroup> _splitwiseGroups = [];

  static const _typeLabels = ['Income', 'Expense', 'Transfer', 'Investment'];

  @override
  void initState() {
    super.initState();
    _loadCachedFormData();
    //_loadFormData();
    _applyPrefill();

    // Setup listener for charges to auto-adjust amount
    _chargesController.addListener(_onChargesChanged);
  }

  void _onChargesChanged() {
    // Only apply auto-adjustment for expense type
    if (_selectedType != 1) return;

    final currentAmount = double.tryParse(_amountController.text) ?? 0;
    final newCharges = double.tryParse(_chargesController.text) ?? 0;

    // Calculate net amount (what was actually paid)
    final netAmount = currentAmount + _previousCharges;

    // Calculate new transaction amount: net - new charges
    final newAmount = netAmount - newCharges;

    // Only update if the new amount is valid and different
    if (newAmount > 0 && (newAmount - currentAmount).abs() > 0.01) {
      _amountController.text = formatPlainNumber(newAmount);
    }

    // Update tracked charges
    _previousCharges = newCharges;
  }

  void _applyPrefill() {
    final tx = widget.prefill;
    if (tx == null) return;
    if (widget.isEdit) _selectedType = 1;
    switch (tx.type.toLowerCase()) {
      case 'income':
        _selectedType = 0;
        break;
      case 'expense':
        _selectedType = 1;
        break;
      case 'transfer':
        _selectedType = 2;
        break;
      case 'investment':
        _selectedType = 3;
        break;
    }
    _amountController.text = formatPlainNumber(tx.amount, fullPrecision: true);
    _chargesController.text = tx.charges > 0
        ? formatPlainNumber(tx.charges, fullPrecision: true)
        : '';
    _previousCharges = tx.charges;
    _descController.text = tx.description;
    try {
      _selectedDate = DateTime.parse(tx.date);
    } catch (_) {}
    if (tx.time != null) {
      final parts = tx.time!.split(':');
      if (parts.length >= 2) {
        _selectedTime = TimeOfDay(
          hour: int.tryParse(parts[0]) ?? 0,
          minute: int.tryParse(parts[1]) ?? 0,
        );
      }
    }
    if (tx.category != null) _selectedCategory = tx.category!;
    if (tx.subCategory != null) _selectedSubCategory = tx.subCategory!;
    if (tx.accountName != null) {
      _selectedAccount = tx.accountName!;
      _selectedFromAccount = tx.accountName!;
    }

    // For Transfer: accountName is the from account
    if (tx.type.toLowerCase() == 'transfer' && tx.accountName != null) {
      _selectedFromAccount = tx.accountName!;
    }
    // For Investment: accountName is the from (bank) account, investmentAccountName is the to account
    if (tx.type.toLowerCase() == 'investment') {
      if (tx.accountName != null) _selectedFromAccount = tx.accountName!;
      if (tx.investmentAccountName != null)
        _selectedToAccount = tx.investmentAccountName!;
    }

    // MCC Location (if credit card transaction)
    if (tx.mccCodeId != null && tx.mccCodeId!.isNotEmpty) {
      _selectedMccCodeId = tx.mccCodeId!;
    }
    if (tx.mccLocationId != null && tx.mccLocationId!.isNotEmpty) {
      _selectedMccLocationId = tx.mccLocationId!;
    }
    if (tx.creditCardCapId != null && tx.creditCardCapId!.isNotEmpty) {
      _selectedCreditCardCapId = tx.creditCardCapId!;
    }

    // Splitwise details
    final sw = tx.splitwiseDetails;
    if (sw != null && sw.isNotEmpty) {
      _showSplitwise = true;
      final first = sw.first;
      if (first is Map) {
        final groupId =
            (first['groupId'] ?? first['splitwiseGroupId'])?.toString();
        _splitType = (first['splitType'] ?? 'Equal').toString();
        if (groupId != null) {
          _pendingSplitwiseGroupId = groupId;
        }
      }
      // Collect friend IDs from splitwise details
      _pendingSplitwiseMemberIds = sw
          .where((e) => e is Map)
          .map((e) {
            final id = (e['friendId'] ?? e['userId'] ?? e['splitwiseUserId'])
                ?.toString();
            return id;
          })
          .where((id) => id != null)
          .cast<String>()
          .toList();
      // Also collect friend names as fallback for direct matching
      _pendingSplitwiseFriendNames = sw
          .where((e) => e is Map && e['friendName'] != null)
          .map((e) => e['friendName'].toString())
          .toList();

      for (final entry in sw.whereType<Map>()) {
        final amount = double.tryParse(
          (entry['splitedAmount'] ?? entry['splitAmount'] ?? '').toString(),
        );
        if (amount == null || amount <= 0) continue;
        final fid =
            (entry['friendId'] ?? entry['userId'] ?? entry['splitwiseUserId'])
                ?.toString();
        final fname = entry['friendName']?.toString();
        if (fid != null && fid.isNotEmpty) {
          _pendingSplitwiseAmountsByMemberId[fid] = amount;
        }
        if (fname != null && fname.isNotEmpty) {
          _pendingSplitwiseAmountsByFriendName[fname] = amount;
        }
      }

      // Only friends' shares are stored, so the user's own share is whatever
      // of the expense is left after them. Without it the edit form would
      // drop the user from the split and hand their share to the friends.
      final friendAmounts = sw
          .whereType<Map>()
          .map((entry) =>
              double.tryParse(
                (entry['splitedAmount'] ?? entry['splitAmount'] ?? '')
                    .toString(),
              ) ??
              0)
          .toList();
      final friendTotal =
          friendAmounts.fold<double>(0, (sum, amount) => sum + amount);
      final myShare =
          double.parse((tx.amount - friendTotal).toStringAsFixed(2));
      final amounts = [...friendAmounts, if (myShare > 0.005) myShare];
      if (myShare > 0.005) _pendingMyShare = myShare;

      // The split type isn't stored; unequal shares can only be a custom
      // split, otherwise reopening as Equal would re-divide the amount.
      if (first is! Map || first['splitType'] == null) {
        final unequal = amounts.isNotEmpty &&
            amounts.reduce((a, b) => a > b ? a : b) -
                    amounts.reduce((a, b) => a < b ? a : b) >
                0.01;
        _splitType = unequal ? 'Custom' : 'Equal';
      }
    }

    // Fallback: use top-level splitwise fields from the transaction
    if (tx.includeSplitwise || tx.splitwiseGroupId != null) {
      _showSplitwise = true;
      if (tx.splitwiseGroupId != null && _pendingSplitwiseGroupId == null) {
        _pendingSplitwiseGroupId = tx.splitwiseGroupId;
      }
      if (tx.splitType != null) {
        _splitType = tx.splitType!;
      }
      if (tx.splitwiseUserIds != null && _pendingSplitwiseMemberIds.isEmpty) {
        _pendingSplitwiseMemberIds =
            tx.splitwiseUserIds!.map((e) => e.toString()).toList();
      }
    }
  }

  String? _pendingSplitwiseGroupId;

  /// The user's own share of the split being edited, if they had one.
  double? _pendingMyShare;
  List<String> _pendingSplitwiseMemberIds = [];
  List<String> _pendingSplitwiseFriendNames = [];
  final Map<String, double> _pendingSplitwiseAmountsByMemberId = {};
  final Map<String, double> _pendingSplitwiseAmountsByFriendName = {};

  void _applyFormData({
    required List<Category> cats,
    required List<BankAccount> banks,
    required List<CreditCardAccount> cards,
    required List<InvestmentAccount> invs,
    required List<CreditCardCap> caps,
    required List<SplitwiseGroup> groups,
    required List<Map<String, dynamic>> mccLocations,
  }) {
    if (!mounted) return;
    setState(() {
      _apiCategories = cats;
      _bankAccounts = banks;
      _creditCards = cards;
      _investmentAccounts = invs;
      _creditCardCaps = caps;
      _mccLocations = mccLocations;
      _splitwiseGroups = groups;
      if (cats.isNotEmpty && _selectedCategory.isEmpty) {
        _selectedCategory = cats.first.name;
        if (cats.first.subCategories.isNotEmpty) {
          _selectedSubCategory = cats.first.subCategories.first.name;
        }
      }
      if (banks.isNotEmpty && _selectedAccount.isEmpty) {
        _selectedAccount = banks.first.name;
      }
      if (banks.isNotEmpty && _selectedFromAccount.isEmpty) {
        _selectedFromAccount = banks.first.name;
      }
      if (invs.isNotEmpty && _selectedToAccount.isEmpty && _selectedType == 3) {
        _selectedToAccount = invs.first.name;
      }
      if (banks.isNotEmpty &&
          _selectedToAccount.isEmpty &&
          _selectedType == 2 &&
          banks.length > 1) {
        _selectedToAccount = banks[1].name;
      }
      if (groups.isNotEmpty && _selectedGroup.isEmpty) {
        _selectedGroup = groups.first.name;
      }

      _syncSelectedCapWithAccount();

      // Resolve pending splitwise prefill
      if ((_pendingSplitwiseGroupId != null ||
              _pendingSplitwiseMemberIds.isNotEmpty ||
              _pendingSplitwiseFriendNames.isNotEmpty) &&
          groups.isNotEmpty) {
        SplitwiseGroup? matchedGroup;

        // Try to match by group ID first
        if (_pendingSplitwiseGroupId != null) {
          matchedGroup =
              groups.where((g) => g.id == _pendingSplitwiseGroupId).firstOrNull;
        }

        // If no group ID, find the group that contains the most matching friends
        if (matchedGroup == null && _pendingSplitwiseMemberIds.isNotEmpty) {
          int bestMatchCount = 0;
          for (final g in groups) {
            final matchCount = _pendingSplitwiseMemberIds
                .where((fid) =>
                    g.members.any((m) => m.friendId == fid || m.id == fid))
                .length;
            if (matchCount > bestMatchCount) {
              bestMatchCount = matchCount;
              matchedGroup = g;
            }
          }
        }

        if (matchedGroup != null) {
          _selectedGroup = matchedGroup.name;
          _selectedPeople.clear();
          // Match members by friendId or member id
          for (final fid in _pendingSplitwiseMemberIds) {
            final m = matchedGroup.members
                .where((m) => m.friendId == fid || m.id == fid)
                .firstOrNull;
            if (m != null) _selectedPeople.add(m.name);
          }
          // If no members matched by ID, fall back to friend names
          if (_selectedPeople.isEmpty &&
              _pendingSplitwiseFriendNames.isNotEmpty) {
            for (final fname in _pendingSplitwiseFriendNames) {
              final m = matchedGroup.members
                  .where((m) => m.name == fname)
                  .firstOrNull;
              if (m != null) {
                _selectedPeople.add(m.name);
              }
            }
          }

          final myShare = _pendingMyShare;
          if (myShare != null) {
            final me = matchedGroup.members
                .where((m) => m.id.trim() == splitwiseCurrentUserId)
                .firstOrNull;
            if (me != null) {
              if (!_selectedPeople.contains(me.name)) {
                _selectedPeople.add(me.name);
              }
              _pendingSplitwiseAmountsByMemberId[me.id] = myShare;
            }
          }

          for (final member in matchedGroup.members) {
            if (!_selectedPeople.contains(member.name)) continue;
            final prefillAmount =
                _pendingSplitwiseAmountsByMemberId[member.id] ??
                    _pendingSplitwiseAmountsByMemberId[member.friendId] ??
                    _pendingSplitwiseAmountsByFriendName[member.name];
            if (prefillAmount == null || prefillAmount <= 0) continue;
            final controller = _customAmountControllers.putIfAbsent(
              member.id,
              () => TextEditingController(),
            );
            controller.text = formatPlainNumber(prefillAmount);
          }
        }
        _pendingSplitwiseGroupId = null;
        _pendingMyShare = null;
        _pendingSplitwiseMemberIds = [];
        _pendingSplitwiseFriendNames = [];
        _pendingSplitwiseAmountsByMemberId.clear();
        _pendingSplitwiseAmountsByFriendName.clear();
      }

      _loading = false;
    });
  }

  Future<void> _loadCachedFormData() async {
    final cache = AppDataCache();
    await cache.loadFromLocal();

    // Groups come from Splitwise. They are only needed up front when editing
    // a split expense; otherwise they load when the split section is opened.
    if (_showSplitwise) {
      try {
        await SplitwiseSessionService.instance.ensureAuthenticated(context);
        await cache.ensureGroups(reauthenticate: _reauthenticateSplitwise);
      } catch (error) {
        // The split section stays open with no groups, so saving is blocked
        // rather than silently dropping the existing split.
        if (mounted) _showValidationError(error.toString());
      }
    }

    try {
      final mccLocations = await DirectSqlService.getAllMCCLocations();
      if (mounted) {
        _applyFormData(
          cats: cache.categories,
          banks: cache.bankAccounts,
          cards: cache.creditCardAccounts,
          invs: cache.investmentAccounts,
          caps: cache.creditCardCaps,
          groups: cache.splitwiseGroups,
          mccLocations: mccLocations,
        );
      }
    } catch (e) {
      print('Error loading MCC locations: $e');
      _applyFormData(
        cats: cache.categories,
        banks: cache.bankAccounts,
        cards: cache.creditCardAccounts,
        invs: cache.investmentAccounts,
        caps: cache.creditCardCaps,
        groups: cache.splitwiseGroups,
        mccLocations: [],
      );
    }
  }

  Future<void> _toggleSplitwise() async {
    if (_loadingSplitwise) return;
    if (_showSplitwise) {
      setState(() => _showSplitwise = false);
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _loadingSplitwise = true);
    try {
      await SplitwiseSessionService.instance.ensureAuthenticated(context);
      final cache = AppDataCache();
      await cache.refreshGroups(reauthenticate: _reauthenticateSplitwise);
      if (!mounted) return;
      setState(() {
        _splitwiseGroups = cache.splitwiseGroups;
        if (_selectedGroup.isEmpty && _splitwiseGroups.isNotEmpty) {
          _selectedGroup = _splitwiseGroups.first.name;
        }
        _showSplitwise = true;
      });
    } catch (error) {
      if (mounted) _showValidationError(error.toString());
    } finally {
      if (mounted) setState(() => _loadingSplitwise = false);
    }
  }

  Future<void> _reauthenticateSplitwise() {
    return SplitwiseSessionService.instance
        .ensureAuthenticated(context, force: true);
  }

  List<String> get _categories {
    if (_apiCategories.isNotEmpty) {
      String typeFilter;
      switch (_selectedType) {
        case 0:
          typeFilter = 'income';
          break;
        case 3:
          typeFilter = 'investment';
          break;
        default:
          typeFilter = 'expense';
      }
      final filtered = _apiCategories
          .where((c) => c.type.toLowerCase() == typeFilter)
          .map((c) => c.name)
          .toList();
      if (filtered.isNotEmpty) return filtered;
      return _apiCategories.map((c) => c.name).toList();
    }
    return [
      'Shopping',
      'Food & Drink',
      'Subscription',
      'Education',
      'Transportation',
      'Entertainment',
      'Health',
      'Others'
    ];
  }

  Map<String, List<String>> get _subCategories {
    if (_apiCategories.isNotEmpty) {
      return {
        for (final c in _apiCategories)
          c.name: c.subCategories.isNotEmpty
              ? c.subCategories.map((s) => s.name).toList()
              : ['Others'],
      };
    }
    return {
      'Shopping': ['Clothing', 'Electronics', 'Groceries', 'Others'],
      'Food & Drink': ['Restaurant', 'Coffee', 'Delivery', 'Others'],
      'Subscription': ['Monthly', 'Yearly', 'Trial', 'Others'],
      'Education': ['Course', 'Books', 'Tuition', 'Others'],
      'Transportation': ['Fuel', 'Parking', 'Public Transit', 'Others'],
      'Entertainment': ['Movies', 'Games', 'Music', 'Others'],
      'Health': ['Medicine', 'Gym', 'Insurance', 'Others'],
      'Others': ['Miscellaneous'],
    };
  }

  List<String> get _accounts {
    final items = <String>[];
    for (final b in _bankAccounts) {
      items.add(b.name);
    }
    for (final c in _creditCards) {
      items.add(c.name);
    }
    if (items.isEmpty)
      return [
        'Chase Bank',
        'Bank of America',
        'Visa ••4521',
        'Mastercard ••8832'
      ];
    return items;
  }

  List<String> get _bankOnlyAccounts {
    final items = <String>[];
    for (final b in _bankAccounts) {
      items.add(b.name);
    }
    for (final c in _creditCards) {
      items.add(c.name);
    }
    if (items.isEmpty) return ['Chase Bank', 'Bank of America'];
    return items;
  }

  List<String> get _investmentAccountNames {
    final items = <String>[];
    for (final a in _investmentAccounts) {
      items.add(a.name);
    }
    if (items.isEmpty) return ['Investment Account'];
    return items;
  }

  bool get _isTransferOrInvestment => _selectedType == 2 || _selectedType == 3;

  static const _pfAccountName = 'PF';
  static const _salaryCategoryName = 'Salary';

  /// PF field shows for new income in the Salary category paid into a bank.
  bool get _showPfField =>
      !widget.isEdit &&
      _selectedType == 0 &&
      _selectedCategory == _salaryCategoryName &&
      _bankAccounts.any((b) => b.name == _selectedAccount);

  InvestmentAccount? get _pfAccount => _investmentAccounts
      .where((a) => a.name.trim().toUpperCase() == _pfAccountName)
      .firstOrNull;

  CreditCardAccount? get _selectedCreditCardAccount {
    final accountName =
        _isTransferOrInvestment ? _selectedFromAccount : _selectedAccount;
    return _creditCards.where((c) => c.name == accountName).firstOrNull;
  }

  String? get _transferCapId =>
      _isTransferOrInvestment && _selectedCreditCardAccount != null
          ? (_selectedCreditCardCapId.trim().isEmpty
              ? null
              : _selectedCreditCardCapId)
          : null;

  String? get _transferMccCodeId =>
      _isTransferOrInvestment && _selectedCreditCardAccount != null
          ? (_selectedMccCodeId.trim().isEmpty ? null : _selectedMccCodeId)
          : null;

  String? get _transferMccLocationId => _isTransferOrInvestment &&
          _selectedCreditCardAccount != null
      ? (_selectedMccLocationId.trim().isEmpty ? null : _selectedMccLocationId)
      : null;

  bool get _showCardRewardFields => _isTransferOrInvestment
      ? _selectedCreditCardAccount != null
      : _selectedType == 1 && _isCreditCard;

  String _accountIdForName(String accountName) {
    final bank = _bankAccounts.where((b) => b.name == accountName).firstOrNull;
    if (bank != null) return bank.id;

    return _creditCards.where((c) => c.name == accountName).firstOrNull?.id ??
        '';
  }

  List<CreditCardCap> get _availableCreditCardCaps {
    final card = _selectedCreditCardAccount;
    if (card == null) return const <CreditCardCap>[];
    return _creditCardCaps.where((cap) => cap.creditCardId == card.id).toList();
  }

  CreditCardCap? get _selectedCreditCardCap {
    if (_selectedCreditCardCapId.isEmpty) return null;
    return _availableCreditCardCaps
        .where((cap) => cap.id == _selectedCreditCardCapId)
        .firstOrNull;
  }

  void _syncSelectedCapWithAccount() {
    final caps = _availableCreditCardCaps;
    if (caps.isEmpty) {
      _selectedCreditCardCapId = '';
      return;
    }

    final isSelectedCapAvailable =
        caps.any((cap) => cap.id == _selectedCreditCardCapId);
    if (!isSelectedCapAvailable) {
      _selectedCreditCardCapId = caps.first.id;
    }
  }

  List<String> get _splitGroups => _splitwiseGroups.map((g) => g.name).toList();

  List<String> get _splitPeople =>
      _selectedSplitwiseGroup?.members.map((m) => m.name).toList() ?? const [];

  SplitwiseGroup? get _selectedSplitwiseGroup {
    if (_splitwiseGroups.isEmpty || _selectedGroup.isEmpty) {
      return null;
    }
    return _splitwiseGroups.firstWhere(
      (g) => g.name == _selectedGroup,
      orElse: () => _splitwiseGroups.first,
    );
  }

  List<SplitwiseMember> get _selectedSplitwiseMembers {
    final group = _selectedSplitwiseGroup;
    if (group == null) return const [];
    return group.members
        .where((m) => _selectedPeople.contains(m.name))
        .toList();
  }

  double get _equalSplitAmount {
    final totalAmount = double.tryParse(_amountController.text.trim()) ?? 0;
    if (_selectedPeople.isEmpty) return 0;
    return totalAmount / _selectedPeople.length;
  }

  /// Split type sent to the expense service: a shares split is saved as the
  /// custom amounts it works out to.
  String get _apiSplitType => _splitType == 'Equal' ? 'equal' : 'custom';

  int _sharesFor(String memberId) => _shareCounts[memberId] ?? 1;

  /// Each selected member's amount under the 'Shares' split, keyed by member
  /// id. Works in paise and hands the leftover to the largest remainders, so
  /// the amounts always add up to the total exactly.
  Map<String, double> get _shareSplitAmounts {
    final members = _selectedSplitwiseMembers;
    final totalAmount = double.tryParse(_amountController.text.trim()) ?? 0;
    final totalCents = (totalAmount * 100).round();
    final totalShares =
        members.fold<int>(0, (sum, m) => sum + _sharesFor(m.id));
    if (totalShares == 0 || totalCents <= 0) {
      return {for (final m in members) m.id: 0};
    }

    final cents = <int>[];
    final remainders = <int>[];
    for (final m in members) {
      final scaled = totalCents * _sharesFor(m.id);
      cents.add(scaled ~/ totalShares);
      remainders.add(scaled % totalShares);
    }
    final leftover = totalCents - cents.fold<int>(0, (sum, c) => sum + c);
    final byRemainder = List<int>.generate(members.length, (i) => i)
      ..sort((a, b) => remainders[b].compareTo(remainders[a]));
    for (var i = 0; i < leftover; i++) {
      cents[byRemainder[i]]++;
    }

    return {
      for (var i = 0; i < members.length; i++) members[i].id: cents[i] / 100,
    };
  }

  double get _budgetPercent {
    final card =
        _creditCards.where((c) => c.name == _selectedAccount).firstOrNull;
    if (card != null && card.totalLimit > 0) {
      return card.usedAmount / card.totalLimit;
    }
    final cap = _creditCardCaps.firstOrNull;
    if (cap != null && cap.capTotalAmount > 0) {
      return cap.capCurrentAmount / cap.capTotalAmount;
    }
    return 0.57;
  }

  void _showValidationError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: const Color(0xFFEF4444),
      ),
    );
  }

  Future<void> _submitTransaction() async {
    final formValid = _formKey.currentState!.validate();

    // Validate tappable fields
    bool tappableValid = true;
    final isTransferOrInvestment = _selectedType == 2 || _selectedType == 3;
    setState(() {
      if (isTransferOrInvestment) {
        // Validate from/to accounts
        _accountError = null;
        _categoryError = null;
        _subCategoryError = null;
        if (_selectedFromAccount.isEmpty) {
          _fromAccountError = 'Please select a from account';
          tappableValid = false;
        } else {
          _fromAccountError = null;
        }
        if (_selectedToAccount.isEmpty) {
          _toAccountError = 'Please select a to account';
          tappableValid = false;
        } else {
          _toAccountError = null;
        }
      } else {
        // Validate single account + category/subcategory
        _fromAccountError = null;
        _toAccountError = null;
        if (_selectedAccount.isEmpty) {
          _accountError = 'Please select an account';
          tappableValid = false;
        } else {
          _accountError = null;
        }
        if (_selectedCategory.isEmpty) {
          _categoryError = 'Please select a category';
          tappableValid = false;
        } else {
          _categoryError = null;
        }
        if (_selectedSubCategory.isEmpty) {
          _subCategoryError = 'Please select a sub category';
          tappableValid = false;
        } else {
          _subCategoryError = null;
        }
      }
    });

    if (!formValid || !tappableValid) {
      _showValidationError('Please fill in all required fields');
      return;
    }

    // Splitwise validations
    if (_showSplitwise && _selectedType == 1) {
      if (_selectedGroup.isEmpty) {
        _showValidationError('Please select a Splitwise group');
        return;
      }
      if (_selectedPeople.isEmpty) {
        _showValidationError('Please select at least one person to split with');
        return;
      }
      if (_splitType == 'Custom') {
        final totalAmount = double.tryParse(_amountController.text) ?? 0;
        double allocated = 0;
        for (final member in _selectedSplitwiseMembers) {
          final controller = _customAmountControllers[member.id];
          allocated += double.tryParse(controller?.text.trim() ?? '') ?? 0;
        }
        if (allocated <= 0) {
          _showValidationError('Please enter custom amounts for each person');
          return;
        }
        final remaining = totalAmount - allocated;
        if (remaining.abs() > 0.01) {
          _showValidationError(
            'Custom amounts must equal the total amount (₹${remaining.toStringAsFixed(2)} remaining)',
          );
          return;
        }
      }
    }

    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final amount = double.tryParse(_amountController.text) ?? 0;
      final transactionDate = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );
      final dateStr =
          '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}'
          '${widget.isEdit ? ' ${_selectedTime.hour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}:00' : ''}';

      final catObj = _apiCategories.firstWhere(
        (c) => c.name == _selectedCategory,
        orElse: () => Category(id: '', name: _selectedCategory),
      );
      final subCatObj = catObj.subCategories.isNotEmpty
          ? catObj.subCategories.firstWhere(
              (s) => s.name == _selectedSubCategory,
              orElse: () => catObj.subCategories.first,
            )
          : SubCategory(id: '', name: _selectedSubCategory);

      // ── Edit mode: call update handlers ──
      if (widget.isEdit && widget.prefill != null) {
        final body = <String, dynamic>{
          'id': widget.prefill!.id,
          'amount': amount,
          'date': dateStr,
          'description': _descController.text,
          'categoryId': catObj.id,
          'subCategoryId': subCatObj.id,
        };

        // Add charges for expense edit
        if (_selectedType == 1) {
          final charges = double.tryParse(_chargesController.text) ?? 0;
          body['charges'] = charges;
        }

        // Splitwise for expense edit
        if (_selectedType == 1 &&
            _showSplitwise &&
            _splitwiseGroups.isNotEmpty) {
          final isCreditCard =
              _creditCards.any((c) => c.name == _selectedAccount);
          if (isCreditCard) {
            final card =
                _creditCards.firstWhere((c) => c.name == _selectedAccount);
            body['account'] = {'type': 'Credit Card', 'id': card.id};
            body['accountId'] = card.id;
          } else {
            final bank = _bankAccounts.firstWhere(
              (b) => b.name == _selectedAccount,
              orElse: () =>
                  BankAccount(id: '', name: _selectedAccount, balance: 0),
            );
            body['account'] = {'type': 'Bank', 'id': bank.id};
            body['accountId'] = bank.id;
          }

          body['includeSplitwise'] = true;
          final group = _splitwiseGroups.firstWhere(
            (g) => g.name == _selectedGroup,
            orElse: () => _splitwiseGroups.first,
          );
          body['splitwiseGroupId'] = group.id;
          body['splitwiseUserIds'] = _selectedPeople
              .map((name) => group.members
                  .firstWhere((m) => m.name == name,
                      orElse: () => group.members.first)
                  .id)
              .toList();
          body['splitType'] = _apiSplitType;
          if (_splitType == 'Shares') {
            body['customAmounts'] = _shareSplitAmounts;
          } else if (_splitType == 'Custom') {
            final customAmounts = <String, double>{};
            final selectedMembers = group.members
                .where((m) => _selectedPeople.contains(m.name))
                .toList();
            for (final member in selectedMembers) {
              final val = double.tryParse(
                _customAmountControllers[member.id]?.text.trim() ?? '',
              );
              if (val != null && val > 0) {
                customAmounts[member.id] = val;
              }
            }
            if (customAmounts.isNotEmpty) {
              body['customAmounts'] = customAmounts;
            }
          }
        }

        switch (_selectedType) {
          case 0:
            await DirectSqlService.updateIncomeTransaction(
              transactionId: widget.prefill!.id,
              amount: amount,
              accountId: _accountIdForName(_selectedAccount),
              categoryId: catObj.id,
              subCategoryId: subCatObj.id,
              notes: _descController.text,
              date: transactionDate,
            );
            break;
          case 1:
            final isCreditCard =
                _creditCards.any((c) => c.name == _selectedAccount);
            if (isCreditCard) {
              final card =
                  _creditCards.firstWhere((c) => c.name == _selectedAccount);
              body['account'] = {'type': 'Credit Card', 'id': card.id};
              body['accountId'] = card.id;
              if (_selectedCreditCardCapId.trim().isNotEmpty) {
                body['capId'] = _selectedCreditCardCapId;
              }
            } else {
              final bank = _bankAccounts.firstWhere(
                (b) => b.name == _selectedAccount,
                orElse: () =>
                    BankAccount(id: '', name: _selectedAccount, balance: 0),
              );
              body['account'] = {'type': 'Bank', 'id': bank.id};
              body['accountId'] = bank.id;
              body.remove('capId');
            }
            await DirectExpenseService.updateExpense(
              id: body['id'] as String,
              amount: (body['amount'] as num).toDouble(),
              charges: (body['charges'] as num?)?.toDouble() ?? 0,
              date: body['date'] as String,
              description: body['description']?.toString(),
              account: Map<String, dynamic>.from(body['account'] as Map),
              categoryId: body['categoryId'] as String,
              subCategoryId: body['subCategoryId']?.toString(),
              capId: body['capId']?.toString(),
              mccCodeId: _selectedMccCodeId.trim().isNotEmpty
                  ? _selectedMccCodeId
                  : null,
              mccLocationId: _selectedMccLocationId.trim().isNotEmpty
                  ? _selectedMccLocationId
                  : null,
              updateSplitwise: _showSplitwise,
              includeSplitwise: body['includeSplitwise'] == true,
              splitwiseGroupId: body['splitwiseGroupId']?.toString(),
              splitwiseUserIds: (body['splitwiseUserIds'] as List?)
                  ?.map((e) => e.toString())
                  .toList(),
              splitType: body['splitType']?.toString(),
              customAmounts: (body['customAmounts'] as Map?)?.map(
                (key, value) =>
                    MapEntry(key.toString(), (value as num).toDouble()),
              ),
              reauthenticateSplitwise: _reauthenticateSplitwise,
            );
            break;
          case 2:
            await DirectSqlService.updateTransferTransaction(
              transactionId: widget.prefill!.id,
              amount: amount,
              fromAccountId: _accountIdForName(_selectedFromAccount),
              toAccountId: _accountIdForName(_selectedToAccount),
              notes: _descController.text,
              date: transactionDate,
              capId: _transferCapId,
              mccCodeId: _transferMccCodeId,
              mccLocationId: _transferMccLocationId,
            );
            break;
          case 3:
            final investmentAccount = _investmentAccounts.firstWhere(
              (a) => a.name == _selectedToAccount,
              orElse: () => InvestmentAccount(id: '', name: _selectedToAccount),
            );
            await DirectSqlService.updateInvestmentTransaction(
              transactionId: widget.prefill!.id,
              amount: amount,
              fromAccountId: _accountIdForName(_selectedFromAccount),
              investmentAccountId: investmentAccount.id,
              notes: _descController.text,
              date: transactionDate,
              capId: _transferCapId,
              mccCodeId: _transferMccCodeId,
              mccLocationId: _transferMccLocationId,
            );
            break;
        }

        _showTransactionToast(
          '${_transactionLabel(_selectedType)} updated successfully',
        );

        if (mounted) Navigator.pop(context, true);
        return;
      }

      // ── Create mode (existing logic) ──
      switch (_selectedType) {
        case 0: // Income
          final pfAmount = _showPfField
              ? double.tryParse(_pfController.text.trim()) ?? 0
              : 0.0;
          if (pfAmount > 0) {
            final pfAccount = _pfAccount;
            if (pfAccount == null) {
              throw StateError(
                  'No active investment account named "$_pfAccountName"');
            }
            await DirectSqlService.addSalaryWithPf(
              netAmount: amount,
              pfAmount: pfAmount,
              accountId: _accountIdForName(_selectedAccount),
              pfAccountId: pfAccount.id,
              categoryId: catObj.id,
              subCategoryId: subCatObj.id,
              notes: _descController.text,
              date: transactionDate,
            );
            break;
          }
          await DirectSqlService.addIncomeTransaction(
            amount: amount,
            accountId: _accountIdForName(_selectedAccount),
            categoryId: catObj.id,
            subCategoryId: subCatObj.id,
            notes: _descController.text,
            date: transactionDate,
          );
          break;
        case 1: // Expense
          final isCreditCard =
              _creditCards.any((c) => c.name == _selectedAccount);
          Map<String, dynamic> account;
          if (isCreditCard) {
            final card =
                _creditCards.firstWhere((c) => c.name == _selectedAccount);
            account = {'type': 'Credit Card', 'id': card.id};
          } else {
            final bank = _bankAccounts.firstWhere(
              (b) => b.name == _selectedAccount,
              orElse: () =>
                  BankAccount(id: '', name: _selectedAccount, balance: 0),
            );
            account = {'type': 'Bank', 'id': bank.id};
          }
          final charges = double.tryParse(_chargesController.text) ?? 0;
          List<String>? splitUserIds;
          if (_showSplitwise && _splitwiseGroups.isNotEmpty) {
            final group = _splitwiseGroups.firstWhere(
              (g) => g.name == _selectedGroup,
              orElse: () => _splitwiseGroups.first,
            );
            splitUserIds = _selectedPeople
                .map((name) => group.members
                    .firstWhere((m) => m.name == name,
                        orElse: () => group.members.first)
                    .id)
                .toList();
          }
          await DirectExpenseService.addExpense(
            account: account,
            amount: amount,
            charges: charges,
            date: dateStr,
            description: _descController.text,
            categoryId: catObj.id,
            subCategoryId: subCatObj.id,
            capId: _isCreditCard && _selectedCreditCardCapId.trim().isNotEmpty
                ? _selectedCreditCardCapId
                : null,
            mccLocationId:
                _isCreditCard && _selectedMccLocationId.trim().isNotEmpty
                    ? _selectedMccLocationId
                    : null,
            includeSplitwise: _showSplitwise,
            splitwiseGroupId: _showSplitwise && _splitwiseGroups.isNotEmpty
                ? _splitwiseGroups
                    .firstWhere((g) => g.name == _selectedGroup,
                        orElse: () => _splitwiseGroups.first)
                    .id
                : null,
            splitwiseUserIds: splitUserIds,
            splitType: _showSplitwise ? _apiSplitType : null,
            customAmounts: _showSplitwise && _splitType == 'Shares'
                ? _shareSplitAmounts
                : _showSplitwise && _splitType == 'Custom'
                    ? () {
                        final m = <String, double>{};
                        final selectedMembers =
                            (_selectedSplitwiseGroup?.members ??
                                    const <SplitwiseMember>[])
                                .where((member) =>
                                    _selectedPeople.contains(member.name))
                                .toList();
                        for (final member in selectedMembers) {
                          final val = double.tryParse(
                            _customAmountControllers[member.id]?.text.trim() ??
                                '',
                          );
                          if (val != null && val > 0) m[member.id] = val;
                        }
                        return m.isNotEmpty ? m : null;
                      }()
                    : null,
            reauthenticateSplitwise:
                _showSplitwise ? _reauthenticateSplitwise : null,
          );
          break;
        case 2: // Transfer
          await DirectSqlService.addTransferTransaction(
            amount: amount,
            fromAccountId: _accountIdForName(_selectedFromAccount),
            toAccountId: _accountIdForName(_selectedToAccount),
            notes: _descController.text,
            date: transactionDate,
            capId: _transferCapId,
            mccCodeId: _transferMccCodeId,
            mccLocationId: _transferMccLocationId,
          );
          break;
        case 3: // Investment
          final inv = _investmentAccounts.firstWhere(
            (a) => a.name == _selectedToAccount,
            orElse: () => InvestmentAccount(id: '', name: _selectedToAccount),
          );
          await DirectSqlService.addInvestmentTransaction(
            amount: amount,
            fromAccountId: _accountIdForName(_selectedFromAccount),
            investmentAccountId: inv.id,
            notes: _descController.text,
            date: transactionDate,
            capId: _transferCapId,
            mccCodeId: _transferMccCodeId,
            mccLocationId: _transferMccLocationId,
          );
          break;
      }

      _showTransactionToast(
        '${_transactionLabel(_selectedType)} added successfully',
      );

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _transactionLabel(int type) {
    switch (type) {
      case 0:
        return 'Income';
      case 1:
        return 'Expense';
      case 2:
        return 'Transfer';
      case 3:
        return 'Investment';
      default:
        return 'Transaction';
    }
  }

  void _showTransactionToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: const Color(0xFF16A34A),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String get _formattedDate {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${_selectedDate.day} ${months[_selectedDate.month - 1]} ${_selectedDate.year}';
  }

  String get _formattedTime {
    final h = _selectedTime.hourOfPeriod == 0 ? 12 : _selectedTime.hourOfPeriod;
    final m = _selectedTime.minute.toString().padLeft(2, '0');
    final period = _selectedTime.period == DayPeriod.am ? 'AM' : 'PM';
    return '$h:$m $period';
  }

  @override
  void dispose() {
    _amountController.dispose();
    _pfController.dispose();
    _chargesController.dispose();
    _descController.dispose();
    for (final c in _customAmountControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        backgroundColor: const Color(0xFFF5F5F8),
        appBar: AppBar(
          backgroundColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
            onPressed: () => Navigator.pop(context),
          ),
          title: Text(widget.isEdit ? 'Update Transaction' : 'Add Transaction',
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B))),
          centerTitle: true,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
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
          widget.isEdit ? 'Update Transaction' : 'Add Transaction',
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1E293B),
          ),
        ),
        centerTitle: true,
      ),
      body: Stack(
        children: [
          SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Type Selector ──
                  _buildTypeTabs(),
                  const SizedBox(height: 24),

                  // ── Budget Alert ──
                  if (_selectedType == 1) ...[
                    _buildBudgetAlert(),
                    const SizedBox(height: 16),
                  ],

                  // ── Amount ──
                  _buildTextField(
                    label: 'Amount',
                    controller: _amountController,
                    hint: '0',
                    icon: Icons.currency_rupee_outlined,
                    keyboardType: const TextInputType.numberWithOptions(
                        signed: true, decimal: true),
                    prefix: '₹ ',
                    readOnly: widget.fromNotification ||
                        widget.fromUnaudited ||
                        widget.lockFields.contains('amount'),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                          RegExp(r'^-?\d*\.?\d*')),
                    ],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Enter amount';
                      final parsed = double.tryParse(v.trim());
                      if (parsed == null) return 'Enter a valid amount';
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),

                  // ── Charges (Expense only, enabled in edit mode) ──
                  if (_selectedType == 1) ...[
                    _buildTextField(
                      label: 'Charges',
                      controller: _chargesController,
                      hint: '0',
                      icon: Icons.discount_outlined,
                      keyboardType: const TextInputType.numberWithOptions(
                          signed: false, decimal: true),
                      prefix: '₹ ',
                      readOnly: widget.lockFields.contains('charges'),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                            RegExp(r'^\d*\.?\d*')),
                      ],
                      validator: (v) {
                        if (v != null && v.trim().isNotEmpty) {
                          final parsed = double.tryParse(v.trim());
                          if (parsed == null)
                            return 'Enter a valid charges amount';
                          if (parsed < 0) return 'Charges cannot be negative';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    // ── Net Amount Display ──
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      child: Builder(
                        builder: (context) {
                          final amount =
                              double.tryParse(_amountController.text) ?? 0;
                          final charges =
                              double.tryParse(_chargesController.text) ?? 0;
                          final netAmount = amount + charges;
                          return Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Net Amount',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              Text(
                                '₹${netAmount.toStringAsFixed(2)}',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: netAmount >= 0
                                      ? const Color(0xFF5BC5A7)
                                      : const Color(0xFFEF4444),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // ── Date & Time ──
                  _buildDateTimeField(),
                  const SizedBox(height: 16),

                  // ── Account / From-To Accounts ──
                  if (_selectedType == 2 || _selectedType == 3) ...[
                    // From Account
                    _buildTappableField(
                      label: 'From Account',
                      value: _selectedFromAccount,
                      icon: Icons.account_balance_outlined,
                      onTap: widget.fromNotification ||
                              widget.fromUnaudited ||
                              widget.lockFields.contains('account')
                          ? null
                          : () => _showFromAccountPicker(),
                      errorText: _fromAccountError,
                    ),
                    const SizedBox(height: 16),
                    if (_showCardRewardFields) ...[
                      _buildCreditCardCapField(),
                      const SizedBox(height: 16),
                      _buildMccLocationField(),
                      const SizedBox(height: 16),
                    ],
                    // To Account
                    _buildTappableField(
                      label: 'To Account',
                      value: _selectedToAccount,
                      icon: _selectedType == 3
                          ? Icons.trending_up
                          : Icons.account_balance_outlined,
                      onTap: widget.lockFields.contains('account')
                          ? null
                          : () => _showToAccountPicker(),
                      errorText: _toAccountError,
                    ),
                    const SizedBox(height: 16),
                  ] else ...[
                    _buildTappableField(
                      label: 'Account',
                      value: _selectedAccount,
                      icon: _isCreditCard
                          ? Icons.credit_card
                          : Icons.account_balance_outlined,
                      onTap: widget.fromNotification ||
                              widget.fromUnaudited ||
                              widget.lockFields.contains('account')
                          ? null
                          : () => _showAccountPicker(),
                      errorText: _accountError,
                    ),
                    const SizedBox(height: 16),

                    // ── Credit Cap ──
                    if (_selectedType == 1 && _isCreditCard) ...[
                      _buildCreditCardCapField(),
                      const SizedBox(height: 16),
                      // ── MCC Location ──
                      _buildMccLocationField(),
                      const SizedBox(height: 16),
                    ],

                    // ── Category & Sub Category ──
                    _buildCategoryRow(),
                    const SizedBox(height: 16),

                    // ── PF contribution (new Salary income only) ──
                    if (_showPfField) ...[
                      _buildTextField(
                        label: 'PF contribution (employee + employer)',
                        controller: _pfController,
                        hint: 'Optional',
                        icon: Icons.savings_outlined,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        prefix: '₹ ',
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'^\d*\.?\d*')),
                        ],
                        validator: (v) {
                          final text = v?.trim() ?? '';
                          if (text.isEmpty) return null;
                          final parsed = double.tryParse(text);
                          if (parsed == null || parsed < 0) {
                            return 'Enter a valid amount';
                          }
                          if (parsed > 0 && _pfAccount == null) {
                            return 'No investment account named "$_pfAccountName"';
                          }
                          return null;
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 6, left: 4),
                        child: Text(
                          'Amount = salary credited. Saves salary as amount + PF, '
                          'and invests the PF into "$_pfAccountName".',
                          style: TextStyle(
                              fontSize: 12, color: Colors.grey.shade600),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ],

                  // ── Description ──
                  _buildTextField(
                    label: 'Description',
                    controller: _descController,
                    hint: 'Add a description...',
                    icon: Icons.notes_outlined,
                    maxLines: 2,
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Enter a description'
                        : null,
                  ),

                  // ── Splitwise Toggle (edit mode) ──
                  if (widget.isEdit && _selectedType == 1) ...[
                    const SizedBox(height: 16),
                    GestureDetector(
                      onTap: _toggleSplitwise,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 24,
                            height: 24,
                            child: Checkbox(
                              value: _showSplitwise,
                              onChanged: (_) => _toggleSplitwise(),
                              activeColor: const Color(0xFF1E293B),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(4)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'Edit Splitwise',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // ── Splitwise Form ──
                  if (_showSplitwise && _selectedType == 1) ...[
                    const SizedBox(height: 16),
                    _buildSplitwiseForm(),
                  ],

                  const SizedBox(height: 32),

                  // ── Bottom Buttons ──
                  if (!widget.isEdit && _selectedType == 1)
                    Row(
                      children: [
                        Expanded(child: _buildSubmitButton()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: SizedBox(
                            height: 52,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                if (!_showSplitwise) {
                                  // Validate required fields before opening Splitwise
                                  final errors = <String>[];
                                  final amount = double.tryParse(
                                          _amountController.text.trim()) ??
                                      0;
                                  if (amount <= 0) errors.add('Amount');
                                  if (_selectedAccount.isEmpty)
                                    errors.add('Account');
                                  if (_selectedCategory.isEmpty)
                                    errors.add('Category');
                                  if (_selectedSubCategory.isEmpty)
                                    errors.add('Sub Category');
                                  if (_descController.text.trim().isEmpty)
                                    errors.add('Description');
                                  if (errors.isNotEmpty) {
                                    _showValidationError(
                                      'Please fill ${errors.join(", ")} before adding Splitwise',
                                    );
                                    return;
                                  }
                                }
                                await _toggleSplitwise();
                              },
                              icon: Image.asset(
                                  'assets/images/splitwise_logo.png',
                                  width: 20,
                                  height: 20),
                              label: const Text(
                                'Splitwise',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1E293B),
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: Colors.grey.shade300),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  else
                    _buildSubmitButton(),
                ],
              ),
            ),
          ),
          if (_loadingSplitwise)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0x99000000),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: Colors.white),
                      SizedBox(height: 16),
                      Text(
                        'Loading Splitwise...',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Type Tabs ──
  Widget _buildTypeTabs() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFEEEEF0),
        borderRadius: BorderRadius.circular(30),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        children: List.generate(_typeLabels.length, (i) {
          final selected = _selectedType == i;
          return Expanded(
            child: GestureDetector(
              onTap: () {
                FocusManager.instance.primaryFocus?.unfocus();
                setState(() {
                  _selectedType = i;
                  if (!widget.fromNotification) {
                    // Sync account fields when switching between types.
                    if (i == 2 || i == 3) {
                      // Switching to Transfer/Investment: carry Account → From Account
                      if (_selectedAccount.isNotEmpty) {
                        _selectedFromAccount = _selectedAccount;
                      }
                    } else {
                      // Switching to Income/Expense: carry From Account → Account
                      if (_selectedFromAccount.isNotEmpty) {
                        _selectedAccount = _selectedFromAccount;
                      }
                    }
                  }
                  final cats = _categories;
                  _syncSelectedCapWithAccount();
                  if (cats.isNotEmpty) {
                    _selectedCategory = cats.first;
                    final subs =
                        _subCategories[_selectedCategory] ?? ['Others'];
                    _selectedSubCategory = subs.first;
                  }
                });
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
                decoration: BoxDecoration(
                  color: selected ? Colors.black : Colors.transparent,
                  borderRadius: BorderRadius.circular(26),
                ),
                child: Center(
                  child: Text(
                    _typeLabels[i],
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.white : Colors.grey.shade600,
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  // ── Budget Alert ──
  Widget _buildBudgetAlert() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFFE082)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 20, color: Color(0xFFF9A825)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Budget Alert',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1E293B),
                  ),
                ),
                Text(
                  'You\'ve spent ${(_budgetPercent * 100).toInt()}% of your monthly budget',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () {},
            child: Icon(Icons.close, size: 16, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
  }

  bool get _isCreditCard =>
      _creditCards.any((c) => c.name == _selectedAccount) ||
      _selectedAccount.contains('••');

  // ── Text Field (matching Add Account style) ──
  Widget _buildTextField({
    required String label,
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    String? prefix,
    String? Function(String?)? validator,
    int maxLines = 1,
    bool readOnly = false,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: controller,
          keyboardType: keyboardType,
          validator: validator,
          maxLines: maxLines,
          readOnly: readOnly,
          inputFormatters: inputFormatters,
          style: readOnly ? TextStyle(color: Colors.grey.shade500) : null,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: Colors.grey.shade400),
            prefixIcon: Icon(icon, color: const Color(0xFF6B7280), size: 20),
            prefixText: prefix,
            prefixStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Color(0xFF1E293B),
            ),
            filled: true,
            fillColor: readOnly ? Colors.grey.shade100 : Colors.white,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: Colors.grey.shade200),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: Colors.grey.shade200),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide:
                  const BorderSide(color: Color(0xFF1E293B), width: 1.5),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: Color(0xFFEF4444)),
            ),
          ),
        ),
      ],
    );
  }

  // ── Date & Time Field ──
  Widget _buildDateTimeField() {
    final locked = widget.fromNotification || widget.fromUnaudited;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Date & Time',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: locked
              ? null
              : () async {
                  FocusManager.instance.primaryFocus?.unfocus();
                  final pickedDate = await showDatePicker(
                    context: context,
                    initialDate: _selectedDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2030),
                  );
                  if (pickedDate != null) {
                    setState(() => _selectedDate = pickedDate);
                  }
                  if (!mounted) return;
                  final pickedTime = await showTimePicker(
                    context: context,
                    initialTime: _selectedTime,
                  );
                  if (pickedTime != null) {
                    setState(() => _selectedTime = pickedTime);
                  }
                },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: locked ? Colors.grey.shade100 : Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Row(
              children: [
                const Icon(Icons.calendar_today_outlined,
                    size: 20, color: Color(0xFF6B7280)),
                const SizedBox(width: 12),
                Text(
                  '$_formattedDate, $_formattedTime',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color:
                        locked ? Colors.grey.shade500 : const Color(0xFF1E293B),
                  ),
                ),
                const Spacer(),
                Icon(Icons.keyboard_arrow_down,
                    size: 20, color: Colors.grey.shade400),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ── Tappable Field (for Account, etc.) ──
  Widget _buildTappableField({
    required String label,
    required String value,
    required IconData icon,
    required VoidCallback? onTap,
    String? errorText,
  }) {
    final hasError = errorText != null && errorText.isNotEmpty;
    final locked = onTap == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: onTap == null
              ? null
              : () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  onTap();
                },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: locked ? Colors.grey.shade100 : Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color:
                    hasError ? const Color(0xFFEF4444) : Colors.grey.shade200,
              ),
            ),
            child: Row(
              children: [
                Icon(icon, size: 20, color: const Color(0xFF6B7280)),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    value.isEmpty ? 'Select...' : value,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: value.isEmpty
                          ? Colors.grey.shade400
                          : locked
                              ? Colors.grey.shade500
                              : const Color(0xFF1E293B),
                    ),
                  ),
                ),
                Icon(Icons.keyboard_arrow_down,
                    size: 20, color: Colors.grey.shade400),
              ],
            ),
          ),
        ),
        if (hasError) ...[
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Text(
              errorText,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFFEF4444),
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ── Credit Card Cap ──
  Widget _buildCreditCardCapField() {
    final caps = _availableCreditCardCaps;
    final selectedCap = _selectedCreditCardCap;
    final hasCaps = caps.isNotEmpty;

    final remainingRewards = selectedCap?.remainingAmount ?? 0;
    final earnedRewards = selectedCap?.capCurrentAmount ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTappableField(
          label: 'Credit Card Cap',
          value: selectedCap?.capName ?? 'No cap available',
          icon: Icons.credit_score,
          onTap: hasCaps ? _showCreditCardCapPicker : null,
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF3E0),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFFFCC80)),
          ),
          child: Row(
            children: [
              const Icon(Icons.credit_score,
                  size: 18, color: Color(0xFFF57C00)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasCaps
                          ? 'Reward cap: ${(selectedCap?.capTotalAmount ?? 0).toStringAsFixed(0)} points'
                          : 'No caps configured for this card',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    Text(
                      hasCaps
                          ? 'Remaining: ${remainingRewards.toStringAsFixed(0)} • Earned: ${earnedRewards.toStringAsFixed(0)} points'
                          : 'Add caps in Credit Card Caps setup',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    if (selectedCap != null && selectedCap.isCombinedRewardCap)
                      _buildCombinedCapNote(selectedCap),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Shared limit of the cap's combined reward cap this statement. Once it is
  /// used up, saving gives 0 points on the linked caps.
  Widget _buildCombinedCapNote(CreditCardCap cap) {
    final left = cap.combinedRemainingAmount;
    final reached = left <= 0;
    final name = cap.combinedRewardCapName.isEmpty
        ? 'combined cap'
        : cap.combinedRewardCapName;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        reached
            ? 'Shared "$name" limit (${cap.combinedRewardCapTotal.toStringAsFixed(0)} pts) '
                'reached this statement: this transaction earns 0 points.'
            : 'Shared "$name": ${left.toStringAsFixed(0)} of '
                '${cap.combinedRewardCapTotal.toStringAsFixed(0)} pts left '
                'this statement',
        style: TextStyle(
          fontSize: 11,
          fontWeight: reached ? FontWeight.w700 : FontWeight.w500,
          color: reached ? const Color(0xFFEF4444) : const Color(0xFF7C3AED),
        ),
      ),
    );
  }

  Map<String, dynamic>? get _selectedMccLocation {
    if (_selectedMccLocationId.isEmpty) return null;
    for (final location in _mccLocations) {
      if (location['id'].toString() == _selectedMccLocationId) return location;
    }
    return null;
  }

  static String _mccLocationSubtitle(Map<String, dynamic> location) {
    final mccName = location['mcc_name']?.toString() ?? '';
    final mccCode = location['mcc_code']?.toString() ?? '-';
    return mccName.isEmpty ? 'MCC $mccCode' : 'MCC $mccCode - $mccName';
  }

  Widget _buildMccLocationField() {
    final selected = _selectedMccLocation;
    final label = selected != null
        ? '${selected['name']} (${_mccLocationSubtitle(selected)})'
        : 'Select MCC Location (Optional)';

    return _buildTappableField(
      label: 'MCC Location',
      value: label,
      icon: Icons.place_outlined,
      onTap: _showMccLocationPicker,
    );
  }

  // ── Submit Button ──
  Widget _buildSubmitButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: _submitting ? null : _submitTransaction,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF1E293B),
          disabledBackgroundColor: Colors.grey.shade300,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          elevation: 0,
        ),
        child: _submitting
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white,
                ),
              )
            : Text(
                widget.isEdit ? 'Update Transaction' : 'Add Transaction',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
      ),
    );
  }

  void _showAccountPicker() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      builder: (ctx) {
        return Padding(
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
              const Text(
                'Select Account',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: _accounts.map((a) {
                    final selected = _selectedAccount == a;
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
                        child: Icon(
                          a.contains('••')
                              ? Icons.credit_card
                              : Icons.account_balance_outlined,
                          size: 20,
                          color: selected
                              ? const Color(0xFF3B3BF9)
                              : Colors.grey.shade600,
                        ),
                      ),
                      title: Text(
                        a,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected
                              ? const Color(0xFF3B3BF9)
                              : const Color(0xFF1E293B),
                        ),
                      ),
                      trailing: selected
                          ? const Icon(Icons.check_circle,
                              color: Color(0xFF3B3BF9), size: 22)
                          : Icon(Icons.circle_outlined,
                              color: Colors.grey.shade300, size: 22),
                      onTap: () {
                        setState(() {
                          _selectedAccount = a;
                          _accountError = null;
                          _syncSelectedCapWithAccount();
                        });
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showCreditCardCapPicker() {
    final caps = _availableCreditCardCaps;
    if (caps.isEmpty) return;

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      builder: (ctx) {
        return Padding(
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
              const Text(
                'Select Credit Card Cap',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: caps.map((cap) {
                    final selected = _selectedCreditCardCapId == cap.id;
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
                        child: Icon(
                          Icons.credit_score,
                          size: 20,
                          color: selected
                              ? const Color(0xFF3B3BF9)
                              : Colors.grey.shade600,
                        ),
                      ),
                      title: Text(
                        cap.capName,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected
                              ? const Color(0xFF3B3BF9)
                              : const Color(0xFF1E293B),
                        ),
                      ),
                      subtitle: Text(
                        cap.isCombinedRewardCap
                            ? 'Remaining: ${cap.remainingAmount.clamp(0, double.infinity).toStringAsFixed(0)} pts '
                                '· shared "${cap.combinedRewardCapName}" '
                                '${cap.combinedRemainingAmount.clamp(0, double.infinity).toStringAsFixed(0)}'
                                '/${cap.combinedRewardCapTotal.toStringAsFixed(0)} left'
                            : 'Remaining: ${cap.remainingAmount.toStringAsFixed(0)} pts',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                      trailing: selected
                          ? const Icon(Icons.check_circle,
                              color: Color(0xFF3B3BF9), size: 22)
                          : Icon(Icons.circle_outlined,
                              color: Colors.grey.shade300, size: 22),
                      onTap: () {
                        setState(() {
                          _selectedCreditCardCapId = cap.id;
                        });
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openMccLocationManager(BuildContext sheetContext) async {
    Navigator.pop(sheetContext);
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const MCCLocationScreen()),
    );
    try {
      final locations = await DirectSqlService.getAllMCCLocations();
      if (!mounted) return;
      setState(() {
        _mccLocations = locations;
        if (_selectedMccLocation == null) _selectedMccLocationId = '';
      });
    } catch (e) {
      print('Error reloading MCC locations: $e');
    }
  }

  void _showMccLocationPicker() {
    var query = '';

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final q = query.trim().toLowerCase();
            final items = q.isEmpty
                ? _mccLocations
                : _mccLocations
                    .where((l) =>
                        '${l['name']} ${l['mcc_code']} ${l['mcc_name']}'
                            .toLowerCase()
                            .contains(q))
                    .toList();

            return Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                20,
                20,
                32 + MediaQuery.of(ctx).viewInsets.bottom,
              ),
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
                  const Text(
                    'Select MCC Location',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: InputDecoration(
                      hintText: 'Search by name or MCC',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onChanged: (v) => setSheetState(() => query = v),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final location = items[index];
                        final locationId = location['id'].toString();
                        final selected = _selectedMccLocationId == locationId;

                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: selected
                                  ? const Color(0xFF3B3BF9)
                                      .withValues(alpha: 0.1)
                                  : const Color(0xFFF3F4F6),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              Icons.place,
                              size: 20,
                              color: selected
                                  ? const Color(0xFF3B3BF9)
                                  : Colors.grey.shade600,
                            ),
                          ),
                          title: Text(
                            location['name']?.toString() ?? '',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight:
                                  selected ? FontWeight.w600 : FontWeight.w500,
                              color: selected
                                  ? const Color(0xFF3B3BF9)
                                  : const Color(0xFF1E293B),
                            ),
                          ),
                          subtitle: Text(
                            _mccLocationSubtitle(location),
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          trailing: selected
                              ? const Icon(Icons.check_circle,
                                  color: Color(0xFF3B3BF9), size: 22)
                              : Icon(Icons.circle_outlined,
                                  color: Colors.grey.shade300, size: 22),
                          onTap: () {
                            setState(() => _selectedMccLocationId = locationId);
                            Navigator.pop(ctx);
                          },
                        );
                      },
                    ),
                  ),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        _mccLocations.isEmpty
                            ? 'No MCC locations yet'
                            : 'No locations match your search',
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.edit_location_alt_outlined,
                        color: Color(0xFF3B3BF9)),
                    title: const Text(
                      'Manage MCC Locations',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF3B3BF9),
                      ),
                    ),
                    subtitle: Text(
                      'Add, edit or delete locations',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    onTap: () => _openMccLocationManager(ctx),
                  ),
                  _buildClearMccLocationButton(ctx),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildClearMccLocationButton(BuildContext sheetContext) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedMccLocationId = '';
          _selectedMccCodeId = '';
        });
        Navigator.pop(sheetContext);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Colors.grey.shade200),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.clear, size: 20, color: Colors.grey.shade600),
            const SizedBox(width: 12),
            Text(
              'Clear Selection',
              style: TextStyle(
                fontSize: 14,
                color: Colors.grey.shade600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showFromAccountPicker() {
    _showGenericAccountPicker(
      title: 'Select From Account',
      accounts: _bankOnlyAccounts,
      selected: _selectedFromAccount,
      onSelected: (val) {
        setState(() {
          _selectedFromAccount = val;
          _fromAccountError = null;
          _syncSelectedCapWithAccount();
        });
      },
    );
  }

  void _showToAccountPicker() {
    final accounts =
        _selectedType == 3 ? _investmentAccountNames : _bankOnlyAccounts;
    _showGenericAccountPicker(
      title: 'Select To Account',
      accounts: accounts,
      selected: _selectedToAccount,
      onSelected: (val) {
        setState(() {
          _selectedToAccount = val;
          _toAccountError = null;
        });
      },
    );
  }

  void _showGenericAccountPicker({
    required String title,
    required List<String> accounts,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      builder: (ctx) {
        return Padding(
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
              Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: accounts.map((a) {
                    final isSel = selected == a;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: isSel
                              ? const Color(0xFF3B3BF9).withValues(alpha: 0.1)
                              : const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.account_balance_outlined,
                          size: 20,
                          color: isSel
                              ? const Color(0xFF3B3BF9)
                              : Colors.grey.shade600,
                        ),
                      ),
                      title: Text(
                        a,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: isSel ? FontWeight.w600 : FontWeight.w500,
                          color: isSel
                              ? const Color(0xFF3B3BF9)
                              : const Color(0xFF1E293B),
                        ),
                      ),
                      trailing: isSel
                          ? const Icon(Icons.check_circle,
                              color: Color(0xFF3B3BF9), size: 22)
                          : Icon(Icons.circle_outlined,
                              color: Colors.grey.shade300, size: 22),
                      onTap: () {
                        onSelected(a);
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Category & Sub Category ──
  Widget _buildCategoryRow() {
    final subs = _subCategories[_selectedCategory] ?? ['Others'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTappableField(
          label: 'Category',
          value: _selectedCategory,
          icon: Icons.category_outlined,
          errorText: _categoryError,
          onTap: () => _showDropdownMenu(
            items: _categories,
            selected: _selectedCategory,
            onSelected: (val) {
              setState(() {
                _selectedCategory = val;
                _categoryError = null;
                _selectedSubCategory =
                    (_subCategories[val] ?? ['Others']).first;
              });
            },
          ),
        ),
        const SizedBox(height: 16),
        _buildTappableField(
          label: 'Sub Category',
          value: _selectedSubCategory,
          icon: Icons.subdirectory_arrow_right,
          errorText: _subCategoryError,
          onTap: () => _showDropdownMenu(
            items: subs,
            selected: _selectedSubCategory,
            onSelected: (val) => setState(() {
              _selectedSubCategory = val;
              _subCategoryError = null;
            }),
          ),
        ),
      ],
    );
  }

  void _showDropdownMenu({
    required List<String> items,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.5,
      ),
      builder: (ctx) {
        return Padding(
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
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: items.map((item) {
                    final isSel = item == selected;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        item,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: isSel ? FontWeight.w600 : FontWeight.w500,
                          color: isSel
                              ? const Color(0xFF1E293B)
                              : const Color(0xFF374151),
                        ),
                      ),
                      trailing: isSel
                          ? const Icon(Icons.check_circle,
                              color: Color(0xFF1E293B), size: 22)
                          : Icon(Icons.circle_outlined,
                              color: Colors.grey.shade300, size: 22),
                      onTap: () {
                        onSelected(item);
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Splitwise Form ──
  Widget _buildSplitwiseForm() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset('assets/images/splitwise_logo.png',
                  width: 20, height: 20),
              const SizedBox(width: 8),
              const Text(
                'Splitwise',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: () => setState(() => _showSplitwise = false),
                child: Icon(Icons.close, size: 18, color: Colors.grey.shade400),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Group
          Text(
            'Group',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: () {
              // Drop focus first, or closing the sheet hands it back to the
              // last text field (Description) and reopens the keyboard.
              FocusManager.instance.primaryFocus?.unfocus();
              showModalBottomSheet(
                context: context,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                ),
                isScrollControlled: true,
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.6,
                ),
                builder: (ctx) => _buildSelectionSheet(
                  ctx,
                  'Select Group',
                  _splitGroups,
                  _selectedGroup,
                  (val) => setState(() {
                    if (_selectedGroup != val) {
                      for (final c in _customAmountControllers.values) {
                        c.dispose();
                      }
                      _customAmountControllers.clear();
                      _shareCounts.clear();
                      _selectedPeople.clear();
                    }
                    _selectedGroup = val;
                  }),
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFF8F8FB),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.group_outlined,
                      size: 16, color: Colors.grey.shade600),
                  const SizedBox(width: 8),
                  Text(
                    _selectedGroup,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: Colors.grey.shade800,
                    ),
                  ),
                  const Spacer(),
                  Icon(Icons.keyboard_arrow_down,
                      size: 16, color: Colors.grey.shade400),
                ],
              ),
            ),
          ),

          const SizedBox(height: 14),

          // Split With
          Text(
            'Split With',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: () {
              // Drop focus first, or closing the sheet hands it back to the
              // last text field (Description) and reopens the keyboard.
              FocusManager.instance.primaryFocus?.unfocus();
              showModalBottomSheet(
                context: context,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                ),
                isScrollControlled: true,
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.6,
                ),
                builder: (ctx) => _buildPeopleSheet(ctx),
              );
            },
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFF8F8FB),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: _selectedPeople.isEmpty
                  ? Text(
                      'Select people...',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade400,
                      ),
                    )
                  : Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _selectedPeople.map((p) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color:
                                const Color(0xFF5BC5A7).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                p,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: Color(0xFF5BC5A7),
                                ),
                              ),
                              const SizedBox(width: 4),
                              GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _selectedPeople.remove(p);
                                    final group = _selectedSplitwiseGroup;
                                    if (group != null) {
                                      final member = group.members
                                          .where((m) => m.name == p)
                                          .firstOrNull;
                                      if (member != null) {
                                        _customAmountControllers
                                            .remove(member.id)
                                            ?.dispose();
                                        _shareCounts.remove(member.id);
                                      }
                                    }
                                  });
                                },
                                child: const Icon(Icons.close,
                                    size: 14, color: Color(0xFF5BC5A7)),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
            ),
          ),

          const SizedBox(height: 14),

          // Split Type
          Text(
            'Split Type',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: ['Equal', 'Shares', 'Custom'].map((type) {
              final selected = _splitType == type;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                      right: type == 'Custom' ? 0 : 4,
                      left: type == 'Equal' ? 0 : 4),
                  child: GestureDetector(
                    onTap: () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      setState(() => _splitType = type);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFF5BC5A7)
                            : const Color(0xFFF8F8FB),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selected
                              ? const Color(0xFF5BC5A7)
                              : Colors.grey.shade200,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            type == 'Equal'
                                ? Icons.drag_handle
                                : type == 'Shares'
                                    ? Icons.pie_chart_outline
                                    : Icons.tune,
                            size: 16,
                            color:
                                selected ? Colors.white : Colors.grey.shade600,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            type,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: selected
                                  ? Colors.white
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),

          // ── Amount Per Friend ──
          if (_selectedPeople.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              'Amount Per Friend',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.grey.shade500,
              ),
            ),
            const SizedBox(height: 6),
            ..._selectedSplitwiseMembers.map((member) {
              final person = member.name;
              if (_splitType == 'Custom') {
                _customAmountControllers.putIfAbsent(
                  member.id,
                  () => TextEditingController(),
                );
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 14,
                      backgroundColor:
                          const Color(0xFF5BC5A7).withValues(alpha: 0.1),
                      child: const Icon(
                        Icons.person,
                        size: 14,
                        color: Color(0xFF5BC5A7),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: Text(
                        person,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF1E293B),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_splitType == 'Shares') ...[
                      _buildShareStepper(member.id),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      flex: 2,
                      child: _splitType == 'Custom'
                          ? TextFormField(
                              controller: _customAmountControllers[member.id],
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setState(() {}),
                              decoration: InputDecoration(
                                hintText: '0',
                                hintStyle:
                                    TextStyle(color: Colors.grey.shade400),
                                prefixText: '₹ ',
                                prefixStyle: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1E293B),
                                ),
                                filled: true,
                                fillColor: const Color(0xFFF8F8FB),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide:
                                      BorderSide(color: Colors.grey.shade200),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide:
                                      BorderSide(color: Colors.grey.shade200),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: const BorderSide(
                                    color: Color(0xFF5BC5A7),
                                    width: 1.5,
                                  ),
                                ),
                              ),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: Color(0xFF1E293B),
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF8F8FB),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.grey.shade200),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  '₹ ${(_splitType == 'Shares' ? _shareSplitAmounts[member.id] ?? 0 : _equalSplitAmount).toStringAsFixed(2)}',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF1E293B),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 10),
            Builder(builder: (_) {
              final totalAmount = double.tryParse(_amountController.text) ?? 0;
              final allocated = _splitType == 'Custom'
                  ? _selectedSplitwiseMembers.fold<double>(
                      0,
                      (sum, member) =>
                          sum +
                          (double.tryParse(
                                _customAmountControllers[member.id]
                                        ?.text
                                        .trim() ??
                                    '',
                              ) ??
                              0),
                    )
                  : totalAmount;
              final remaining = totalAmount - allocated;
              return Column(
                children: [
                  _buildSummaryRow(
                    'Total Amount:',
                    '₹${totalAmount.toStringAsFixed(0)}',
                    const Color(0xFF1E293B),
                  ),
                  const SizedBox(height: 4),
                  _buildSummaryRow(
                    'Allocated:',
                    '₹${allocated.toStringAsFixed(2)}',
                    const Color(0xFF1E293B),
                  ),
                  const SizedBox(height: 4),
                  _buildSummaryRow(
                    'Remaining:',
                    '₹${remaining.toStringAsFixed(2)}',
                    remaining.abs() <= 0.01
                        ? const Color(0xFF22C55E)
                        : remaining < 0
                            ? const Color(0xFFEF4444)
                            : const Color(0xFFF59E0B),
                  ),
                ],
              );
            }),
          ],
        ],
      ),
    );
  }

  /// The − / count / + control for one member's shares. A member always has
  /// at least one share; deselect them to leave them out of the split.
  Widget _buildShareStepper(String memberId) {
    final shares = _sharesFor(memberId);
    Widget button(IconData icon, VoidCallback? onTap) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            icon,
            size: 16,
            color:
                onTap == null ? Colors.grey.shade300 : const Color(0xFF5BC5A7),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF8F8FB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            Icons.remove,
            shares <= 1
                ? null
                : () => setState(() => _shareCounts[memberId] = shares - 1),
          ),
          SizedBox(
            width: 24,
            child: Text(
              '$shares',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1E293B),
              ),
            ),
          ),
          button(
            Icons.add,
            () => setState(() => _shareCounts[memberId] = shares + 1),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(String label, String value, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _buildSelectionSheet(
    BuildContext ctx,
    String title,
    List<String> items,
    String selected,
    ValueChanged<String> onSelected,
  ) {
    return Padding(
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
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: items.map((item) {
                final isSel = item == selected;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: isSel
                          ? const Color(0xFF5BC5A7).withValues(alpha: 0.1)
                          : const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.group,
                        size: 18,
                        color: isSel
                            ? const Color(0xFF5BC5A7)
                            : Colors.grey.shade500),
                  ),
                  title: Text(
                    item,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isSel ? FontWeight.w600 : FontWeight.w500,
                      color: isSel
                          ? const Color(0xFF5BC5A7)
                          : const Color(0xFF1E293B),
                    ),
                  ),
                  trailing: isSel
                      ? const Icon(Icons.check_circle,
                          color: Color(0xFF5BC5A7), size: 22)
                      : Icon(Icons.circle_outlined,
                          color: Colors.grey.shade300, size: 22),
                  onTap: () {
                    onSelected(item);
                    Navigator.pop(ctx);
                  },
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeopleSheet(BuildContext ctx) {
    return StatefulBuilder(
      builder: (context, setSheetState) {
        return Padding(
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
              const Text(
                'Split With',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _selectedPeople
                          ..clear()
                          ..addAll(_splitPeople);
                      });
                      setSheetState(() {});
                    },
                    child: const Text('Select All'),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        final group = _selectedSplitwiseGroup;
                        if (group != null) {
                          for (final member in group.members) {
                            _customAmountControllers
                                .remove(member.id)
                                ?.dispose();
                            _shareCounts.remove(member.id);
                          }
                        }
                        _selectedPeople.clear();
                      });
                      setSheetState(() {});
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: _splitPeople.map((person) {
                    final isSel = _selectedPeople.contains(person);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        radius: 18,
                        backgroundColor: isSel
                            ? const Color(0xFF5BC5A7).withValues(alpha: 0.1)
                            : const Color(0xFFF3F4F6),
                        child: Icon(Icons.person,
                            size: 18,
                            color: isSel
                                ? const Color(0xFF5BC5A7)
                                : Colors.grey.shade500),
                      ),
                      title: Text(
                        person,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: isSel ? FontWeight.w600 : FontWeight.w500,
                          color: isSel
                              ? const Color(0xFF5BC5A7)
                              : const Color(0xFF1E293B),
                        ),
                      ),
                      trailing: Icon(
                        isSel ? Icons.check_box : Icons.check_box_outline_blank,
                        color: isSel
                            ? const Color(0xFF5BC5A7)
                            : Colors.grey.shade300,
                        size: 22,
                      ),
                      onTap: () {
                        setState(() {
                          if (isSel) {
                            _selectedPeople.remove(person);
                            final group = _selectedSplitwiseGroup;
                            if (group != null) {
                              final member = group.members
                                  .where((m) => m.name == person)
                                  .firstOrNull;
                              if (member != null) {
                                _customAmountControllers
                                    .remove(member.id)
                                    ?.dispose();
                                _shareCounts.remove(member.id);
                              }
                            }
                          } else {
                            _selectedPeople.add(person);
                          }
                        });
                        setSheetState(() {});
                      },
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF5BC5A7),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 0,
                  ),
                  child: const Text(
                    'Done',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

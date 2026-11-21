import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../services/app_data_cache.dart';
import '../services/mysql_service.dart';
import '../utils/currency_formatter.dart';

typedef SaveRewardPoints = Future<void> Function({
  required String creditCardId,
  required RewardRedemptionMethod method,
  required int points,
  required DateTime date,
});

class RewardPointRedemptionScreen extends StatefulWidget {
  const RewardPointRedemptionScreen({
    super.key,
    this.initialCreditCardId,
    this.embedded = false,
    this.onSubmittingChanged,
    this.loadAccounts = DirectSqlService.getAllActiveAccounts,
    this.loadRewardPoints = DirectSqlService.getAvailableCreditCardRewardPoints,
    this.loadMethods = DirectSqlService.getRewardRedemptionMethods,
    this.saveRedemption = DirectSqlService.redeemCreditCardRewards,
  });

  final String? initialCreditCardId;
  final bool embedded;
  final ValueChanged<bool>? onSubmittingChanged;
  final Future<ActiveAccountsResult> Function() loadAccounts;
  final Future<double> Function(String) loadRewardPoints;
  final Future<List<RewardRedemptionMethod>> Function(String) loadMethods;
  final SaveRewardPoints saveRedemption;

  @override
  State<RewardPointRedemptionScreen> createState() =>
      _RewardPointRedemptionScreenState();
}

class _RewardPointRedemptionScreenState
    extends State<RewardPointRedemptionScreen> {
  final _valueController = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  List<RewardRedemptionMethod> _methods = [];
  bool _saving = false;
  bool _unconfirmed = false;
  List<CreditCardAccount> _cards = [];
  String? _selectedCardId;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  String? _redemptionType;
  bool _loading = true;
  bool _accountsFailed = false;
  double? _rewardPoints;
  bool _loadingRewards = false;
  bool _rewardsFailed = false;
  int _rewardRequest = 0;

  RewardRedemptionMethod? get _method =>
      _methods.where((method) => method.id == _redemptionType).firstOrNull;

  int? get _enteredPoints => int.tryParse(_valueController.text.trim());
  int get _maximumPoints =>
      (_rewardPoints! * _method!.maxPercentage / 100).floor();
  bool get _canSave =>
      !_saving &&
      !_unconfirmed &&
      !_loadingRewards &&
      !_rewardsFailed &&
      _rewardPoints != null &&
      _methods.isNotEmpty;

  String get _calculatedValue {
    final points = _enteredPoints;
    final method = _method;
    if (points == null || points <= 0 || method == null) return '-';
    return formatINR(
        (BigInt.from(points) * BigInt.from(method.valuePerPoint)).toDouble());
  }

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  @override
  void dispose() {
    _valueController.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    setState(() {
      _loading = true;
      _accountsFailed = false;
    });
    try {
      final accounts = await widget.loadAccounts();
      if (!mounted) return;
      final cards =
          accounts.creditCardAccounts.where((card) => card.isActive).toList();
      final selected = cards
              .where((card) => card.id == widget.initialCreditCardId)
              .firstOrNull ??
          cards.firstOrNull;
      setState(() {
        _cards = cards;
        _selectedCardId = selected?.id;
        _loading = false;
      });
      if (selected != null) _selectCard(selected.id);
    } catch (error) {
      debugPrint(
          '[RewardPointRedemptionScreen] Unable to load accounts: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _accountsFailed = true;
      });
    }
  }

  Future<void> _selectCard(String id) async {
    final request = ++_rewardRequest;
    setState(() {
      _selectedCardId = id;
      _methods = [];
      _redemptionType = null;
      _valueController.clear();
      _rewardPoints = null;
      _loadingRewards = true;
      _rewardsFailed = false;
    });
    try {
      final points = await widget.loadRewardPoints(id);
      if (!mounted || request != _rewardRequest) return;
      final methods = await widget.loadMethods(id);
      if (!mounted || request != _rewardRequest) return;
      if (!points.isFinite || points < 0) {
        throw StateError('Invalid available reward points.');
      }
      setState(() {
        _rewardPoints = points;
        _methods = methods;
        _loadingRewards = false;
      });
    } catch (error) {
      debugPrint(
          '[RewardPointRedemptionScreen] Unable to load reward points: $error');
      if (!mounted || request != _rewardRequest) return;
      setState(() {
        _loadingRewards = false;
        _rewardsFailed = true;
      });
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    if (!_formKey.currentState!.validate()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content:
            Text('Please check the redemption method and points to redeem.'),
        backgroundColor: Color(0xFFEF4444),
      ));
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _saving = true);
    widget.onSubmittingChanged?.call(true);
    try {
      await widget.saveRedemption(
        creditCardId: _selectedCardId!,
        method: _method!,
        points: _enteredPoints!,
        date: _date,
      );
      AppDataCache().invalidateAllTransactionCaches();
      AppDataCache().invalidateAccountsCache();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content:
            Text('Rewards redeemed and statement income added successfully'),
        backgroundColor: Color(0xFF22C55E),
      ));
      Navigator.pop(context, true);
    } catch (error) {
      debugPrint('[RewardPointRedemptionScreen] Redemption failed: $error');
      if (!mounted) return;
      if (error is SqlCommitUnconfirmedException) {
        setState(() => _unconfirmed = true);
        AppDataCache().invalidateAllTransactionCaches();
        AppDataCache().invalidateAccountsCache();
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Failed to redeem rewards: $error'),
        backgroundColor: const Color(0xFFEF4444),
      ));
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        widget.onSubmittingChanged?.call(false);
      }
    }
  }

  Future<void> _selectDate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(1900),
      lastDate: DateUtils.dateOnly(DateTime.now()),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F8),
        resizeToAvoidBottomInset: !widget.embedded,
        appBar: widget.embedded
            ? null
            : AppBar(
                backgroundColor: Colors.white,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
                  onPressed: _saving ? null : () => Navigator.pop(context),
                ),
                title: const Text(
                  'Reward Point Redemption',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1E293B),
                  ),
                ),
                centerTitle: true,
              ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _accountsFailed
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Unable to load credit card accounts.'),
                        TextButton(
                          onPressed: _loadAccounts,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  )
                : _cards.isEmpty
                    ? const Center(
                        child: Text('No active credit card accounts found.'),
                      )
                    : _buildForm(),
      ),
    );
  }

  Widget _buildField({required String label, required Widget child}) {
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
        child,
      ],
    );
  }

  InputDecoration _fieldDecoration(IconData icon, {bool readOnly = false}) {
    return InputDecoration(
      prefixIcon: Icon(icon, color: const Color(0xFF6B7280), size: 20),
      filled: true,
      fillColor: readOnly ? Colors.grey.shade100 : Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
        borderSide: const BorderSide(color: Color(0xFF1E293B), width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFEF4444)),
      ),
    );
  }

  Widget _buildForm() {
    const fieldStyle = TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      color: Color(0xFF1E293B),
    );
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _buildField(
            label: 'Credit card account',
            child: DropdownButtonFormField<String>(
              initialValue: _selectedCardId,
              isExpanded: true,
              style: fieldStyle,
              dropdownColor: Colors.white,
              borderRadius: BorderRadius.circular(14),
              icon: Icon(Icons.keyboard_arrow_down,
                  size: 20, color: Colors.grey.shade400),
              decoration: _fieldDecoration(Icons.account_balance_outlined),
              items: _cards
                  .map((card) => DropdownMenuItem(
                        value: card.id,
                        child: Text(card.name, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: _saving
                  ? null
                  : (id) {
                      if (id != null) _selectCard(id);
                    },
            ),
          ),
          const SizedBox(height: 16),
          _buildField(
            label: 'Date',
            child: InkWell(
              onTap: _saving ? null : _selectDate,
              borderRadius: BorderRadius.circular(14),
              child: InputDecorator(
                decoration:
                    _fieldDecoration(Icons.calendar_today_outlined).copyWith(
                  suffixIcon: Icon(Icons.keyboard_arrow_down,
                      size: 20, color: Colors.grey.shade400),
                ),
                child: Text(DateFormat('dd MMM yyyy').format(_date),
                    style: fieldStyle),
              ),
            ),
          ),
          const SizedBox(height: 16),
          _buildField(
            label: 'Total reward points',
            child: InputDecorator(
              decoration:
                  _fieldDecoration(Icons.stars_outlined, readOnly: true),
              child: Text(
                _loadingRewards
                    ? 'Loading...'
                    : _rewardsFailed
                        ? 'Unavailable'
                        : _rewardPoints == null
                            ? '-'
                            : NumberFormat('#,##0.##').format(_rewardPoints!),
                style: fieldStyle.copyWith(color: Colors.grey.shade500),
              ),
            ),
          ),
          if (_rewardsFailed) ...[
            const Text('Unable to load reward points or redemption methods.'),
            TextButton(
              onPressed: () => _selectCard(_selectedCardId!),
              child: const Text('Retry reward points'),
            ),
          ],
          const SizedBox(height: 16),
          _buildField(
            label: 'Redemption name',
            child: DropdownButtonFormField<String>(
              key: ValueKey('methods-$_selectedCardId-$_loadingRewards'),
              initialValue: _redemptionType,
              isExpanded: true,
              style: fieldStyle,
              dropdownColor: Colors.white,
              borderRadius: BorderRadius.circular(14),
              hint: Text('Select...',
                  style: TextStyle(color: Colors.grey.shade400)),
              icon: Icon(Icons.keyboard_arrow_down,
                  size: 20, color: Colors.grey.shade400),
              decoration: _fieldDecoration(Icons.redeem_outlined),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (id) {
                final method =
                    _methods.where((method) => method.id == id).firstOrNull;
                if (method == null) return 'Select a redemption method';
                if (!method.isStatementRedemption) {
                  return 'Only Statement credit redemption is supported currently.';
                }
                return null;
              },
              items: _methods
                  .map((method) => DropdownMenuItem(
                      value: method.id, child: Text(method.name)))
                  .toList(),
              onChanged: _saving || _loadingRewards
                  ? null
                  : (type) => setState(() => _redemptionType = type),
            ),
          ),
          const SizedBox(height: 16),
          _buildField(
            label: 'Points to redeem',
            child: TextFormField(
              controller: _valueController,
              enabled: !_saving && !_loadingRewards && !_rewardsFailed,
              onChanged: (_) => setState(() {}),
              decoration: _fieldDecoration(Icons.stars_outlined).copyWith(
                hintText: '0',
                hintStyle: TextStyle(color: Colors.grey.shade400),
              ),
              keyboardType: TextInputType.number,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (value) {
                final points = int.tryParse(value?.trim() ?? '');
                if (points == null || points <= 0) {
                  return 'Enter a whole number greater than zero';
                }
                if (_method == null) return 'Select a redemption method';
                if (_method!.valuePerPoint <= 0 ||
                    _method!.charges < 0 ||
                    _method!.maxPercentage < 0 ||
                    _method!.maxPercentage > 100) {
                  return 'Invalid redemption settings';
                }
                if (_rewardPoints == null || points > _maximumPoints) {
                  return 'Maximum redemption: ${_rewardPoints == null ? 0 : _maximumPoints} points';
                }
                if (BigInt.from(points) * BigInt.from(_method!.valuePerPoint) >
                    BigInt.from(99999999)) {
                  return 'Redemption value exceeds the amount limit';
                }
                return null;
              },
            ),
          ),
          const SizedBox(height: 16),
          _buildField(
            label: 'Value of the redemption',
            child: InputDecorator(
              decoration: _fieldDecoration(Icons.currency_rupee_outlined,
                  readOnly: true),
              child: Text(_calculatedValue, style: fieldStyle),
            ),
          ),
          if (_method != null) ...[
            const SizedBox(height: 12),
            Text(
                'Value per point: ${formatINR(_method!.valuePerPoint.toDouble())}'),
            Text(
                'Charges: ${formatINR(_method!.charges.toDouble())} (separate expense)'),
            Text(
                'Maximum redemption: ${_method!.maxPercentage}% of available points'),
            if (!_method!.isStatementRedemption)
              const Text(
                  'Only Statement credit redemption is supported currently.'),
          ],
          if (!_loadingRewards && !_rewardsFailed && _methods.isEmpty)
            const Text(
                'No redemption methods configured for this card. Add Reward Redemption Setup first.'),
          if (_unconfirmed)
            const Text('Save outcome is unconfirmed. Close this form and check '
                'the card balance and transactions before redeeming again.'),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _canSave ? _save : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1E293B),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Add Reward Redemption'),
            ),
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/direct_sql_service.dart';

typedef SaveRewardRedemption = Future<void> Function({
  required String creditCardId,
  required String redemptionName,
  required int valuePerPoint,
  required int charges,
  required int maxRedemptionPercentage,
});

class RewardRedemptionSetupScreen extends StatefulWidget {
  const RewardRedemptionSetupScreen({
    super.key,
    this.embedded = false,
    this.onSubmittingChanged,
    this.loadAccounts = DirectSqlService.getAllActiveAccounts,
    this.saveRedemption = DirectSqlService.createRewardRedemption,
  });

  final Future<ActiveAccountsResult> Function() loadAccounts;
  final bool embedded;
  final ValueChanged<bool>? onSubmittingChanged;
  final SaveRewardRedemption saveRedemption;

  @override
  State<RewardRedemptionSetupScreen> createState() =>
      _RewardRedemptionSetupScreenState();
}

class _RewardRedemptionSetupScreenState
    extends State<RewardRedemptionSetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _value = TextEditingController();
  final _charges = TextEditingController(text: '0');
  final _percentage = TextEditingController();
  List<CreditCardAccount> _cards = [];
  String? _cardId;
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadCards();
  }

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    _charges.dispose();
    _percentage.dispose();
    super.dispose();
  }

  Future<void> _loadCards() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final accounts = await widget.loadAccounts();
      if (!mounted) return;
      setState(() {
        _cards = accounts.creditCardAccounts.where((c) => c.isActive).toList();
        _loading = false;
      });
    } catch (error) {
      debugPrint('[RewardRedemptionSetup] Unable to load cards: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _saving = true);
    widget.onSubmittingChanged?.call(true);
    try {
      await widget.saveRedemption(
        creditCardId: _cardId!,
        redemptionName: _name.text.trim(),
        valuePerPoint: int.parse(_value.text.trim()),
        charges: int.parse(_charges.text.trim()),
        maxRedemptionPercentage: int.parse(_percentage.text.trim()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Reward redemption setup saved successfully'),
        backgroundColor: Color(0xFF22C55E),
      ));
      Navigator.of(context).pop(true);
    } catch (error) {
      debugPrint('[RewardRedemptionSetup] Save failed: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Failed to save reward redemption setup: $error'),
        backgroundColor: const Color(0xFFEF4444),
      ));
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        widget.onSubmittingChanged?.call(false);
      }
    }
  }

  InputDecoration _decoration(IconData icon, {String? hint}) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: Colors.grey.shade200),
    );
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Colors.grey.shade400),
      prefixIcon: Icon(icon, size: 20, color: const Color(0xFF6B7280)),
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: const BorderSide(color: Color(0xFF1E293B), width: 1.5),
      ),
      errorBorder: border.copyWith(
        borderSide: const BorderSide(color: Color(0xFFEF4444)),
      ),
    );
  }

  Widget _field(String label, Widget child) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151),
              )),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }

  Widget _numberField(
      String label, TextEditingController controller, IconData icon,
      {int max = 2147483647}) {
    return _field(
        label,
        TextFormField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: _decoration(icon, hint: '0'),
          validator: (text) {
            final value = int.tryParse(text?.trim() ?? '');
            if (value == null || value < 0 || value > max) {
              return 'Enter a whole number between 0 and $max';
            }
            return null;
          },
        ));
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
                centerTitle: true,
                leading: IconButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back, color: Color(0xFF1E293B)),
                ),
                title: const Text('Reward Redemption Setup',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B),
                    )),
              ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadFailed
                ? Center(
                    child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Unable to load credit card accounts.'),
                      TextButton(
                          onPressed: _loadCards, child: const Text('Retry')),
                    ],
                  ))
                : _cards.isEmpty
                    ? const Center(
                        child: Text('No active credit card accounts found.'))
                    : _buildForm(),
      ),
    );
  }

  Widget _buildForm() {
    return AbsorbPointer(
      absorbing: _saving,
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _field(
                'Credit card account',
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  decoration: _decoration(Icons.credit_card_outlined),
                  dropdownColor: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  hint: const Text('Select a card'),
                  items: _cards
                      .map((card) => DropdownMenuItem(
                            value: card.id,
                            child: Text(card.name,
                                overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (id) => setState(() => _cardId = id),
                  validator: (id) => id == null ? 'Select a credit card' : null,
                )),
            _field(
                'Redemption name',
                TextFormField(
                  controller: _name,
                  decoration: _decoration(Icons.redeem_outlined,
                      hint: 'e.g., Cashback'),
                  validator: (text) {
                    final name = text?.trim() ?? '';
                    if (name.isEmpty || name.runes.length > 255) {
                      return 'Enter a name with 1-255 characters';
                    }
                    return null;
                  },
                )),
            _numberField(
                'Value per point', _value, Icons.currency_rupee_outlined),
            _numberField('Charges', _charges, Icons.receipt_long_outlined),
            _numberField(
                'Maximum redemption percentage (%)', _percentage, Icons.percent,
                max: 100),
            const Text(
              'ID is generated automatically. All numeric values must be whole numbers. '
              'This saves redemption settings only; it does not redeem points.',
              style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
            const SizedBox(height: 24),
            SizedBox(
              height: 50,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E293B),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save',
                        style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

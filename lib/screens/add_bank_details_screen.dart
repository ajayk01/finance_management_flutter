import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/app_data_cache.dart';
import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import '../widgets/card_key_dialog.dart';
import '../widgets/secure_form_page.dart';

/// "More Options" -> Secure Bank Details.
class SecureBankDetailsScreen extends StatelessWidget {
  const SecureBankDetailsScreen({super.key});

  @override
  Widget build(BuildContext context) => const SecureFormPage(
        title: 'Secure Bank Details',
        child: AddBankDetailsForm(),
      );
}

/// Saves a bank account's number, IFSC, branch and customer number for an
/// active bank account that has none saved yet. Account and customer
/// numbers are encrypted on the phone before they are sent to the database
/// (same key and flow as the card details, see [CardCryptoService]).
class AddBankDetailsForm extends StatefulWidget {
  const AddBankDetailsForm({super.key});

  @override
  State<AddBankDetailsForm> createState() => _AddBankDetailsFormState();
}

class _AddBankDetailsFormState extends State<AddBankDetailsForm> {
  final _formKey = GlobalKey<FormState>();
  final _cache = AppDataCache();

  final _accountNumberController = TextEditingController();
  final _ifscController = TextEditingController();
  final _branchController = TextEditingController();
  final _customerNumberController = TextEditingController();

  List<BankAccount> _accounts = [];
  BankAccount? _selected;
  String? _loadError;
  bool _loading = true;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  @override
  void dispose() {
    _accountNumberController.dispose();
    _ifscController.dispose();
    _branchController.dispose();
    _customerNumberController.dispose();
    super.dispose();
  }

  /// Active bank accounts without saved bank details.
  Future<void> _loadAccounts() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _cache.ensureAccounts();
      final saved = await DirectSqlService.getAccountIdsWithBankDetails();
      if (!mounted) return;
      setState(() {
        _accounts = _cache.activeBankAccounts
            .where((a) => !saved.contains(a.id))
            .toList();
        _loading = false;
      });
    } catch (e) {
      debugPrint('[AddBankDetails] load failed: $e');
      if (!mounted) return;
      setState(() {
        _loadError = 'Could not load accounts';
        _loading = false;
      });
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _submitting = true);
    try {
      final key = await unlockEncryptionKey(context);
      if (key == null) return; // user cancelled

      final crypto = CardCryptoService.instance;
      final branch = _branchController.text.trim();
      final customer = _customerNumberController.text.trim();
      await DirectSqlService.saveBankAccountDetails(
        accountId: _selected!.id,
        encryptedAccountNumber:
            await crypto.encryptWith(key, _accountNumberController.text.trim()),
        encryptedIfsc: await crypto.encryptWith(
            key, _ifscController.text.trim().toUpperCase()),
        encryptedBranch:
            branch.isEmpty ? null : await crypto.encryptWith(key, branch),
        encryptedCustomerNumber:
            customer.isEmpty ? null : await crypto.encryptWith(key, customer),
      );

      if (!mounted) return;
      _showSnack('Bank details saved securely', const Color(0xFF22C55E));
      Navigator.pop(context, true);
    } catch (e) {
      _showSnack(unlockErrorMessage(e) ?? 'Failed to save bank details: $e',
          const Color(0xFFEF4444));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showSnack(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), backgroundColor: color));
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.lock_outline, size: 16, color: Colors.grey.shade500),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'All bank details are encrypted on this phone before '
                    'saving.',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _label('Bank Account'),
            const SizedBox(height: 6),
            DropdownButtonFormField<BankAccount>(
              initialValue: _selected,
              isExpanded: true,
              decoration: _decoration(''),
              hint: Text(
                  _loading
                      ? 'Loading...'
                      : _accounts.isEmpty
                          ? 'No accounts left to add'
                          : 'Select a bank account',
                  style: TextStyle(color: Colors.grey.shade400)),
              validator: (v) => v == null ? 'Select a bank account' : null,
              items: _accounts
                  .map((a) => DropdownMenuItem(
                        value: a,
                        child: Text(a.name, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged:
                  _submitting ? null : (v) => setState(() => _selected = v),
            ),
            if (_loadError != null)
              TextButton.icon(
                onPressed: _loadAccounts,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text('$_loadError. Retry'),
              )
            else if (!_loading && _accounts.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Every active bank account already has its details saved.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                ),
              ),
            const SizedBox(height: 16),
            _label('Account Number'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _accountNumberController,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(20),
              ],
              decoration: _decoration('e.g. 50100123456789'),
              validator: (v) {
                final t = v?.trim() ?? '';
                if (t.isEmpty) return 'Enter the account number';
                if (t.length < 6) return 'Enter a valid account number';
                return null;
              },
            ),
            const SizedBox(height: 16),
            _label('IFSC'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _ifscController,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]')),
                LengthLimitingTextInputFormatter(11),
                _UpperCaseFormatter(),
              ],
              decoration: _decoration('e.g. HDFC0001234'),
              validator: (v) {
                final t = (v ?? '').trim().toUpperCase();
                if (t.isEmpty) return 'Enter the IFSC';
                if (!RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch(t)) {
                  return 'IFSC is 4 letters, 0, then 6 letters/digits';
                }
                return null;
              },
            ),
            const SizedBox(height: 16),
            _label('Branch (optional)'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _branchController,
              textCapitalization: TextCapitalization.words,
              // Keeps the encrypted value within BRANCH VARCHAR(512).
              inputFormatters: [LengthLimitingTextInputFormatter(100)],
              decoration: _decoration('e.g. Anna Nagar, Chennai'),
            ),
            const SizedBox(height: 16),
            _label('Customer Number (optional)'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _customerNumberController,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(20),
              ],
              decoration: _decoration('Customer ID / CIF number'),
            ),
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E293B),
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: Colors.grey.shade300,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  elevation: 0,
                ),
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.lock_outline, size: 18),
                label: const Text('Save Securely',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Color(0xFF374151),
        ),
      );

  InputDecoration _decoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey.shade400),
      ).applyDefaults(Theme.of(context).inputDecorationTheme);
}

class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
          TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: newValue.text.toUpperCase());
}

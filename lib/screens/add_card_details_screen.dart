import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_data_cache.dart';
import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import '../widgets/card_key_dialog.dart';
import '../widgets/secure_form_page.dart';

/// "More Options" -> Secure Card Details: the form on its own page.
class SecureCardDetailsScreen extends StatelessWidget {
  const SecureCardDetailsScreen({super.key});

  @override
  Widget build(BuildContext context) => const SecureFormPage(
        title: 'Secure Card Details',
        child: AddCardDetailsSheet(embedded: true),
      );
}

/// A bank account or credit card that can get card details.
class _CardAccount {
  const _CardAccount(this.id, this.name, {required this.isBank});
  final String id;
  final String name;
  final bool isBank;
}

/// Form to save a card's number, expiry, CVV and network for a bank account
/// or credit card that has none saved yet. Number, expiry and CVV are
/// encrypted on the phone before they are sent to the database (see
/// [CardCryptoService]).
class AddCardDetailsSheet extends StatefulWidget {
  const AddCardDetailsSheet(
      {super.key, this.embedded = false, this.onSubmittingChanged});
  final bool embedded;
  final ValueChanged<bool>? onSubmittingChanged;

  @override
  State<AddCardDetailsSheet> createState() => _AddCardDetailsSheetState();
}

const _networks = [
  'VISA',
  'MASTERCARD',
  'RUPAY',
  'AMEX',
  'DINERS',
  'DISCOVER',
  'OTHER',
];

class _AddCardDetailsSheetState extends State<AddCardDetailsSheet> {
  final _formKey = GlobalKey<FormState>();
  final _cache = AppDataCache();

  final _numberController = TextEditingController();
  final _validToController = TextEditingController();
  final _cvvController = TextEditingController();

  List<_CardAccount> _accounts = [];
  _CardAccount? _selectedCard;
  String? _loadError;
  String? _network;
  bool _networkPickedByUser = false;
  bool _loading = true;
  bool _submitting = false;
  bool _showCvv = false;

  @override
  void initState() {
    super.initState();
    _loadCards();
  }

  @override
  void dispose() {
    _numberController.dispose();
    _validToController.dispose();
    _cvvController.dispose();
    super.dispose();
  }

  /// Active credit cards and bank accounts without saved card details.
  Future<void> _loadCards() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _cache.ensureAccounts();
      final saved = await DirectSqlService.getAccountIdsWithCardDetails();
      if (!mounted) return;
      setState(() {
        _accounts = [
          for (final c in _cache.activeCreditCardAccounts)
            if (!saved.contains(c.id)) _CardAccount(c.id, c.name, isBank: false),
          for (final b in _cache.activeBankAccounts)
            if (!saved.contains(b.id)) _CardAccount(b.id, b.name, isBank: true),
        ];
        _loading = false;
      });
    } catch (e) {
      debugPrint('[AddCardDetails] load failed: $e');
      if (!mounted) return;
      setState(() {
        _loadError = 'Could not load accounts';
        _loading = false;
      });
    }
  }

  String get _digits => _numberController.text.replaceAll(' ', '');

  void _onNumberChanged(String _) {
    if (_networkPickedByUser) return;
    final detected = _detectNetwork(_digits);
    if (detected != _network) setState(() => _network = detected);
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _submitting = true);
    widget.onSubmittingChanged?.call(true);
    try {
      final crypto = CardCryptoService.instance;
      final key = await unlockEncryptionKey(context);
      if (key == null) return; // user cancelled

      await DirectSqlService.saveCardDetails(
        accountId: _selectedCard!.id,
        encryptedCardNumber: await crypto.encryptWith(key, _digits),
        encryptedValidTo:
            await crypto.encryptWith(key, _validToController.text.trim()),
        encryptedCvv: await crypto.encryptWith(key, _cvvController.text.trim()),
        encryptedPaymentNetwork: await crypto.encryptWith(key, _network!),
      );

      if (!mounted) return;
      _showSnack('Card details saved securely', const Color(0xFF22C55E));
      Navigator.pop(context, true);
    } catch (e) {
      _showSnack(unlockErrorMessage(e) ?? 'Failed to save card details: $e',
          const Color(0xFFEF4444));
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        widget.onSubmittingChanged?.call(false);
      }
    }
  }

  void _showSnack(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), backgroundColor: color));
  }


  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      color: widget.embedded ? const Color(0xFFF5F5F8) : Colors.white,
      padding: EdgeInsets.only(bottom: widget.embedded ? 0 : bottomInset),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.lock_outline,
                      size: 16, color: Colors.grey.shade500),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'All card details are encrypted on this phone before '
                      'saving.',
                      style:
                          TextStyle(fontSize: 13, color: Colors.grey.shade500),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              _label('Account'),
              const SizedBox(height: 6),
              DropdownButtonFormField<_CardAccount>(
                initialValue: _selectedCard,
                isExpanded: true,
                decoration: _decoration(''),
                hint: Text(
                    _loading
                        ? 'Loading...'
                        : _accounts.isEmpty
                            ? 'No accounts left to add'
                            : 'Select a credit card or bank account',
                    style: TextStyle(color: Colors.grey.shade400)),
                validator: (v) => v == null ? 'Select an account' : null,
                items: _accounts
                    .map((a) => DropdownMenuItem(
                          value: a,
                          child: Row(
                            children: [
                              Icon(
                                a.isBank
                                    ? Icons.account_balance_outlined
                                    : Icons.credit_card,
                                size: 18,
                                color: Colors.grey.shade600,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(a.name,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ))
                    .toList(),
                onChanged: _submitting
                    ? null
                    : (v) => setState(() => _selectedCard = v),
              ),
              if (_loadError != null)
                TextButton.icon(
                  onPressed: _loadCards,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text('$_loadError. Retry'),
                )
              else if (!_loading && _accounts.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'Every active credit card and bank account already has '
                    'card details saved.',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                  ),
                ),
              const SizedBox(height: 16),
              _label('Card Number'),
              const SizedBox(height: 6),
              TextFormField(
                controller: _numberController,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.creditCardNumber],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(19),
                  _CardNumberFormatter(),
                ],
                decoration: _decoration('1234 5678 9012 3456'),
                onChanged: _onNumberChanged,
                validator: (_) {
                  final d = _digits;
                  if (d.isEmpty) return 'Enter the card number';
                  if (d.length < 12 || !_luhnValid(d)) {
                    return 'Enter a valid card number';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('Valid To'),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _validToController,
                          keyboardType: TextInputType.number,
                          autofillHints: const [
                            AutofillHints.creditCardExpirationDate
                          ],
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(4),
                            _ExpiryFormatter(),
                          ],
                          decoration: _decoration('MM/YY'),
                          validator: _validateExpiry,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('CVV'),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _cvvController,
                          keyboardType: TextInputType.number,
                          obscureText: !_showCvv,
                          autofillHints: const [
                            AutofillHints.creditCardSecurityCode
                          ],
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(4),
                          ],
                          decoration: _decoration('•••').copyWith(
                            suffixIcon: IconButton(
                              icon: Icon(
                                _showCvv
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                                size: 20,
                              ),
                              onPressed: () =>
                                  setState(() => _showCvv = !_showCvv),
                            ),
                          ),
                          validator: (v) {
                            final t = v?.trim() ?? '';
                            if (t.length < 3) return 'Enter the CVV';
                            return null;
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _label('Payment Network'),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                key: ValueKey(_network),
                initialValue: _network,
                isExpanded: true,
                decoration: _decoration(''),
                hint: Text('Select network',
                    style: TextStyle(color: Colors.grey.shade400)),
                validator: (v) => v == null ? 'Select the network' : null,
                items: _networks
                    .map((n) => DropdownMenuItem(value: n, child: Text(n)))
                    .toList(),
                onChanged: _submitting
                    ? null
                    : (v) => setState(() {
                          _network = v;
                          _networkPickedByUser = true;
                        }),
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
      ),
    );
  }

  String? _validateExpiry(String? v) {
    final t = v?.trim() ?? '';
    final m = RegExp(r'^(\d{2})/(\d{2})$').firstMatch(t);
    if (m == null) return 'Use MM/YY';
    final month = int.parse(m.group(1)!);
    if (month < 1 || month > 12) return 'Invalid month';
    return null;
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

/// "1234567890123456" -> "1234 5678 9012 3456" (AMEX: 4-6-5).
class _CardNumberFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(' ', '');
    final isAmex = RegExp(r'^3[47]').hasMatch(digits);
    final groups = isAmex ? const [4, 6, 5] : const [4, 4, 4, 4, 3];
    final buffer = StringBuffer();
    var i = 0;
    for (final size in groups) {
      if (i >= digits.length) break;
      if (buffer.isNotEmpty) buffer.write(' ');
      final end = (i + size).clamp(0, digits.length);
      buffer.write(digits.substring(i, end));
      i = end;
    }
    if (i < digits.length) buffer.write(digits.substring(i));
    final text = buffer.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

/// "0829" -> "08/29".
class _ExpiryFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll('/', '');
    final text = digits.length > 2
        ? '${digits.substring(0, 2)}/${digits.substring(2)}'
        : digits;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

/// Standard card-number checksum.
bool _luhnValid(String digits) {
  var sum = 0;
  var doubleIt = false;
  for (var i = digits.length - 1; i >= 0; i--) {
    var d = digits.codeUnitAt(i) - 48;
    if (doubleIt) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
    doubleIt = !doubleIt;
  }
  return sum % 10 == 0;
}

/// Best guess of the network from the first digits.
String? _detectNetwork(String d) {
  if (d.isEmpty) return null;
  if (d.startsWith('4')) return 'VISA';
  if (RegExp(r'^3[47]').hasMatch(d)) return 'AMEX';
  if (RegExp(r'^(36|38|30[0-5])').hasMatch(d)) return 'DINERS';
  if (RegExp(r'^(5[1-5]|2[2-7])').hasMatch(d)) return 'MASTERCARD';
  if (RegExp(r'^6011').hasMatch(d)) return 'DISCOVER';
  if (RegExp(r'^(60|65|81|82|508|353|356)').hasMatch(d)) return 'RUPAY';
  return null;
}

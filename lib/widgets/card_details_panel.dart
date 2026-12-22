import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import 'card_key_dialog.dart';

/// The saved secure details of an account, shown masked:
/// page 1 = bank account details (bank accounts only), then the card
/// details; swipe between them. Each page's eye icon asks for the phone's
/// lock every time, then decrypts and shows the real values. Renders
/// nothing if the account has neither saved.
class CardDetailsPanel extends StatefulWidget {
  const CardDetailsPanel({
    super.key,
    required this.accountId,
    this.isBankAccount = false,
  });

  final String accountId;
  final bool isBankAccount;

  @override
  State<CardDetailsPanel> createState() => _CardDetailsPanelState();
}

class _CardDetailsPanelState extends State<CardDetailsPanel> {
  EncryptedBankDetails? _bank;
  EncryptedCardDetails? _card;
  bool _loading = true;
  int _page = 0;

  static const _pageHeight = 200.0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        widget.isBankAccount
            ? DirectSqlService.getBankAccountDetails(widget.accountId)
            : Future<EncryptedBankDetails?>.value(),
        DirectSqlService.getCardDetails(widget.accountId),
      ]);
      if (!mounted) return;
      setState(() {
        _bank = results[0] as EncryptedBankDetails?;
        _card = results[1] as EncryptedCardDetails?;
      });
    } catch (e) {
      debugPrint('[CardDetailsPanel] load failed: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();
    final bank = _bank;
    final card = _card;
    final pages = <Widget>[
      if (bank != null) _BankDetailsView(details: bank),
      if (card != null) _CardDetailsView(details: card),
    ];
    if (pages.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        children: [
          SizedBox(
            height: _pageHeight,
            child: pages.length == 1
                ? pages.single
                : PageView(
                    onPageChanged: (i) => setState(() => _page = i),
                    children: [
                      for (final p in pages)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: p,
                        ),
                    ],
                  ),
          ),
          if (pages.length > 1) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < pages.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: _page == i ? 16 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: _page == i
                          ? const Color(0xFF1E293B)
                          : Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _page == 0 ? 'Swipe for card details' : 'Swipe for account details',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Pages ──────────────────────────────────────────────────

class _BankDetailsView extends StatelessWidget {
  const _BankDetailsView({required this.details});
  final EncryptedBankDetails details;

  @override
  Widget build(BuildContext context) {
    final branch = details.branch;
    final customer = details.customerNumber;
    // Positions in the decrypted list.
    final branchAt = branch == null ? null : 2;
    final customerAt = customer == null ? null : (branch == null ? 2 : 3);
    return _SecureView(
      title: 'Account Details',
      icon: Icons.account_balance_outlined,
      colors: const [Color(0xFF0F3D3E), Color(0xFF145A5C), Color(0xFF1F7A7C)],
      cipherTexts: [
        details.accountNumber,
        details.ifsc,
        if (branch != null) branch,
        if (customer != null) customer,
      ],
      builder: (plain, copy) {
        String? at(int? i) => i == null ? null : plain?[i];
        final accountNumber = plain?[0];
        final customerNumber = at(customerAt);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _FieldLabel('ACCOUNT NUMBER'),
            _BigValue(
              accountNumber ?? '•••• •••• ••••',
              onLongPress: accountNumber == null
                  ? null
                  : () => copy('Account number', accountNumber),
            ),
            const Spacer(),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _Field('IFSC', plain?[1] ?? '•••••••••••')),
                if (customer != null)
                  Expanded(
                    child: _Field('CUSTOMER NO.', customerNumber ?? '••••••',
                        onLongPress: customerNumber == null
                            ? null
                            : () => copy('Customer number', customerNumber)),
                  ),
              ],
            ),
            if (branch != null) ...[
              const SizedBox(height: 8),
              _Field('BRANCH', at(branchAt) ?? '••••••••'),
            ],
          ],
        );
      },
    );
  }
}

class _CardDetailsView extends StatelessWidget {
  const _CardDetailsView({required this.details});
  final EncryptedCardDetails details;

  @override
  Widget build(BuildContext context) {
    return _SecureView(
      title: 'Card Details',
      icon: Icons.credit_card,
      colors: const [Color(0xFF1E293B), Color(0xFF334155), Color(0xFF475569)],
      cipherTexts: [
        details.cardNumber,
        details.validTo,
        details.cvv,
        details.paymentNetwork,
      ],
      builder: (plain, copy) {
        final number = plain?[0];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _FieldLabel('CARD NUMBER'),
            _BigValue(
              number == null ? '••••  ••••  ••••  ••••' : groupCardDigits(number),
              onLongPress:
                  number == null ? null : () => copy('Card number', number),
            ),
            const Spacer(),
            Row(
              children: [
                _Field('VALID TO', plain?[1] ?? '••/••'),
                const SizedBox(width: 32),
                _Field('CVV', plain?[2] ?? '•••'),
                const Spacer(),
                Text(
                  plain?[3] ?? '••••',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

// ─── Masked / revealed card with the eye icon ───────────────

typedef _CopyFn = void Function(String label, String value);

/// Card frame that decrypts [cipherTexts] when the eye icon is tapped
/// (after a fresh phone-lock prompt) and passes the plain values to
/// [builder]; null means masked.
class _SecureView extends StatefulWidget {
  const _SecureView({
    required this.title,
    required this.icon,
    required this.colors,
    required this.cipherTexts,
    required this.builder,
  });

  final String title;
  final IconData icon;
  final List<Color> colors;
  final List<String> cipherTexts;
  final Widget Function(List<String>? plain, _CopyFn copy) builder;

  @override
  State<_SecureView> createState() => _SecureViewState();
}

class _SecureViewState extends State<_SecureView> {
  List<String>? _plain;
  bool _busy = false;

  Future<void> _toggle() async {
    if (_plain != null) {
      setState(() => _plain = null);
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final key = await unlockEncryptionKey(
        context,
        sampleCipherText: widget.cipherTexts.first,
        // Fingerprint / PIN every time the details are unmasked.
        requireFreshAuth: true,
      );
      if (key == null || !mounted) return;
      final crypto = CardCryptoService.instance;
      final plain = [
        // decryptOrPlain: older rows may hold some values as plain text.
        for (final c in widget.cipherTexts) await crypto.decryptOrPlain(key, c),
      ];
      if (mounted) setState(() => _plain = plain);
    } catch (e) {
      debugPrint('[CardDetailsPanel] decrypt failed: $e');
      _snack(unlockErrorMessage(e) ?? 'Could not decrypt the details');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _copy(String label, String value) {
    Clipboard.setData(ClipboardData(text: value));
    _snack('$label copied');
  }

  @override
  Widget build(BuildContext context) {
    final revealed = _plain != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: widget.colors,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(widget.icon, color: Colors.white70, size: 20),
              const SizedBox(width: 8),
              Text(widget.title,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              IconButton(
                tooltip: revealed ? 'Hide' : 'Show',
                onPressed: _toggle,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Icon(
                        revealed
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        color: Colors.white,
                      ),
              ),
            ],
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: widget.builder(_plain, _copy),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Small text pieces ──────────────────────────────────────

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text,
      style: const TextStyle(
          color: Colors.white54, fontSize: 10, letterSpacing: 1));
}

/// Large number line; long-press copies it once revealed.
class _BigValue extends StatelessWidget {
  const _BigValue(this.text, {this.onLongPress});
  final String text;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onLongPress: onLongPress,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
            ),
          ),
        ),
      );
}

class _Field extends StatelessWidget {
  const _Field(this.label, this.value, {this.onLongPress});
  final String label;
  final String value;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _FieldLabel(label),
            const SizedBox(height: 2),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      );
}

/// "4111111111111111" -> "4111  1111  1111  1111" (AMEX: 4-6-5).
String groupCardDigits(String d) {
  final groups = RegExp(r'^3[47]').hasMatch(d) ? [4, 6, 5] : [4, 4, 4, 4, 3];
  final parts = <String>[];
  var i = 0;
  for (final size in groups) {
    if (i >= d.length) break;
    final end = (i + size).clamp(0, d.length);
    parts.add(d.substring(i, end));
    i = end;
  }
  if (i < d.length) parts.add(d.substring(i));
  return parts.join('  ');
}

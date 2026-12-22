import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import '../widgets/card_details_panel.dart' show groupCardDigits;
import '../widgets/card_key_dialog.dart';
import '../widgets/wallet_documents_view.dart';
import 'add_document_screen.dart';
import 'tickets_screen.dart';

/// Wallet, opened from the net worth screen's Wallet button. Its (default)
/// section is Cards: every saved credit and debit card, stacked and masked.
/// Tapping a card asks for the phone's lock (fingerprint / face / PIN),
/// then pulls that one card out of the stack with its real details; only
/// one card is unlocked at a time. The Documents section
/// ([WalletDocumentsView]) lists saved documents and has the Add button.
/// The Tickets section ([TicketsScreen]) lists Bus, Train (IRCTC) and
/// Flight tickets.
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen>
    with WidgetsBindingObserver {
  static const _cardHeight = 200.0;
  // How much of each card shows above the next one while stacked.
  static const _peek = 58.0;
  static const _gap = 16.0;

  /// Selected section: 0 = Cards, 1 = Documents, 2 = Tickets.
  int _section = 0;
  final _documentsKey = GlobalKey<WalletDocumentsViewState>();

  bool _loading = true;
  String? _error;
  List<WalletCard> _cards = [];

  /// Index of the one unlocked card, and its decrypted
  /// [number, validTo, cvv, network]; null = every card locked.
  int? _openIndex;
  List<String>? _openPlain;

  /// Card whose phone-lock prompt / decryption is in progress.
  int? _unlockingIndex;

  bool get _unlocked => _openIndex != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Lock again when the app goes to the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _unlocked) _lock();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cards = await DirectSqlService.getWalletCards();
      if (!mounted) return;
      setState(() {
        _cards = cards;
        _openIndex = null;
        _openPlain = null;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[WalletScreen] getWalletCards failed: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your cards';
        _loading = false;
      });
    }
  }

  void _lock() => setState(() {
        _openIndex = null;
        _openPlain = null;
      });

  /// Tap on card [index]: hides it if it is the open one, otherwise locks
  /// the open card and asks for the phone's lock to unlock just this one.
  Future<void> _onCardTap(int index) async {
    if (_unlockingIndex != null) return;
    if (_openIndex == index) {
      _lock();
      return;
    }
    if (_unlocked) _lock();
    setState(() => _unlockingIndex = index);
    try {
      final d = _cards[index].details;
      final key = await unlockEncryptionKey(
        context,
        sampleCipherText: d.cardNumber,
        // Phone lock every time a card is opened.
        requireFreshAuth: true,
      );
      if (key == null || !mounted) return;
      final crypto = CardCryptoService.instance;
      final plain = [
        // decryptOrPlain: older rows may hold some values as plain text.
        for (final c in [d.cardNumber, d.validTo, d.cvv, d.paymentNetwork])
          await crypto.decryptOrPlain(key, c),
      ];
      if (mounted) {
        setState(() {
          _openIndex = index;
          _openPlain = plain;
        });
      }
    } catch (e) {
      debugPrint('[WalletScreen] unlock failed: $e');
      _snack(unlockErrorMessage(e) ?? 'Could not decrypt the card');
    } finally {
      if (mounted) setState(() => _unlockingIndex = null);
    }
  }

  void _selectSection(int section) {
    if (section == _section) return;
    setState(() {
      _section = section;
      // Leaving Cards locks the open card.
      _openIndex = null;
      _openPlain = null;
    });
  }

  Future<void> _addDocument() async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AddDocumentScreen()),
    );
    if (saved == true) _documentsKey.currentState?.reload();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _copyNumber(String number) {
    Clipboard.setData(ClipboardData(text: number));
    _snack('Card number copied');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF1E293B),
        elevation: 0,
        centerTitle: true,
        title: const Text('Wallet',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          if (_unlocked)
            IconButton(
              tooltip: 'Lock',
              onPressed: _lock,
              icon: const Icon(Icons.lock_outline),
            ),
        ],
      ),
      body: switch (_section) {
        0 => _buildBody(),
        1 => WalletDocumentsView(key: _documentsKey),
        _ => const TicketsScreen(),
      },
      floatingActionButton: _section == 1
          ? FloatingActionButton.extended(
              onPressed: _addDocument,
              backgroundColor: const Color(0xFF1E293B),
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Add document'),
            )
          : null,
      bottomNavigationBar: _buildSectionBar(),
    );
  }

  /// Bottom bar of the wallet's sections, in the same style as the main
  /// app's BottomNavBar: Cards, Documents and Tickets in its first slots.
  Widget _buildSectionBar() {
    // Each slot takes an equal share of the width, so the bar fits
    // narrow phones (fixed 72px slots overflowed).
    const slot = Spacer();
    return BottomAppBar(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      elevation: 8,
      shadowColor: Colors.black26,
      child: SizedBox(
        height: 60,
        child: Row(
          children: [
            _sectionItem(0, Icons.credit_card_rounded, 'Cards'),
            _sectionItem(1, Icons.folder_outlined, 'Documents'),
            _sectionItem(2, Icons.confirmation_number_outlined, 'Tickets'),
            // Empty slots matching BottomNavBar's layout.
            slot,
            slot,
          ],
        ),
      ),
    );
  }

  Widget _sectionItem(int section, IconData icon, String label) {
    final color =
        _section == section ? const Color(0xFF1E293B) : Colors.grey.shade400;
    return Expanded(
      child: InkWell(
        onTap: () => _selectSection(section),
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 4),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: color, fontSize: 10, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _Message(
        icon: Icons.error_outline,
        text: _error!,
        action: TextButton(onPressed: _load, child: const Text('Retry')),
      );
    }
    if (_cards.isEmpty) {
      return const _Message(
        icon: Icons.credit_card_off_outlined,
        text: 'No cards saved yet.\nAdd card details to an account to see '
            'it here.',
      );
    }

    final n = _cards.length;
    final open = _openIndex;
    // Cards below the open one move down so it shows in full.
    const pushDown = _cardHeight - _peek + _gap;
    double topOf(int i) =>
        i * _peek + (open != null && i > open ? pushDown : 0);
    final stackHeight = topOf(n - 1) + _cardHeight;
    const duration = Duration(milliseconds: 350);

    return RefreshIndicator(
      onRefresh: _load,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('Cards',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1E293B))),
                const SizedBox(width: 8),
                Text('$n',
                    style:
                        TextStyle(fontSize: 14, color: Colors.grey.shade500)),
                const Spacer(),
                if (_unlockingIndex != null)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Text(
                    _unlocked
                        ? 'Long-press the number to copy'
                        : 'Tap a card to unlock',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            AnimatedContainer(
              duration: duration,
              curve: Curves.easeOutCubic,
              height: stackHeight,
              child: Stack(
                children: [
                  for (var i = 0; i < n; i++)
                    AnimatedPositioned(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      top: topOf(i),
                      left: 0,
                      right: 0,
                      height: _cardHeight,
                      child: GestureDetector(
                        onTap: () => _onCardTap(i),
                        child: _WalletCardView(
                          card: _cards[i],
                          colors: _palette(_cards[i].isCredit, i),
                          plain: open == i ? _openPlain : null,
                          onCopyNumber: _copyNumber,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _creditPalettes = [
    [Color(0xFF1E293B), Color(0xFF334155), Color(0xFF475569)],
    [Color(0xFF1E1B4B), Color(0xFF3730A3), Color(0xFF4F46E5)],
    [Color(0xFF4A044E), Color(0xFF86198F), Color(0xFFA21CAF)],
    [Color(0xFF7C2D12), Color(0xFFB45309), Color(0xFFD97706)],
  ];
  static const _debitPalettes = [
    [Color(0xFF0F3D3E), Color(0xFF145A5C), Color(0xFF1F7A7C)],
    [Color(0xFF0C4A6E), Color(0xFF0369A1), Color(0xFF0284C7)],
    [Color(0xFF14532D), Color(0xFF15803D), Color(0xFF16A34A)],
  ];

  List<Color> _palette(bool isCredit, int index) {
    final palettes = isCredit ? _creditPalettes : _debitPalettes;
    return palettes[index % palettes.length];
  }
}

/// One card; [plain] = decrypted [number, validTo, cvv, network], or null
/// to show it masked.
class _WalletCardView extends StatelessWidget {
  const _WalletCardView({
    required this.card,
    required this.colors,
    required this.plain,
    required this.onCopyNumber,
  });

  final WalletCard card;
  final List<Color> colors;
  final List<String>? plain;
  final ValueChanged<String> onCopyNumber;

  @override
  Widget build(BuildContext context) {
    final number = plain?[0];
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 10,
            offset: Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.credit_card, color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  card.accountName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  card.isCredit ? 'CREDIT' : 'DEBIT',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  ),
                ),
              ),
            ],
          ),
          const Spacer(),
          GestureDetector(
            onLongPress: number == null ? null : () => onCopyNumber(number),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                number == null
                    ? '••••  ••••  ••••  ••••'
                    : groupCardDigits(number),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ),
          const Spacer(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _field('VALID TO', plain?[1] ?? '••/••'),
              const SizedBox(width: 32),
              _field('CVV', plain?[2] ?? '•••'),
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
      ),
    );
  }

  Widget _field(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: const TextStyle(
                  color: Colors.white54, fontSize: 10, letterSpacing: 1)),
          const SizedBox(height: 2),
          Text(value,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600)),
        ],
      );
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: Colors.grey.shade400),
              const SizedBox(height: 12),
              Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: Colors.grey.shade600)),
              if (action != null) action!,
            ],
          ),
        ),
      );
}

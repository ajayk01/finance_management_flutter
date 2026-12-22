import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import 'card_key_dialog.dart';
import 'document_card.dart';

/// The Wallet's Documents section: every saved document, with its name
/// hidden until the phone's lock (fingerprint / face / PIN) is passed.
/// Tapping a document then shows its details (a card-type document as its
/// card, laid out as it was saved); only one is open at a time.
class WalletDocumentsView extends StatefulWidget {
  const WalletDocumentsView({super.key});

  @override
  State<WalletDocumentsView> createState() => WalletDocumentsViewState();
}

class WalletDocumentsViewState extends State<WalletDocumentsView>
    with WidgetsBindingObserver {
  bool _loading = true;
  String? _error;
  List<WalletDocument> _docs = [];

  /// Decrypted document names by DocumentMeta.ID; null = locked.
  Map<int, String>? _names;

  /// The one open document and its decrypted fields. A position is
  /// [_noPosition] when the field was saved without a card layout.
  int? _openId;
  List<DocumentCardField> _openFields = const [];
  static const _noPosition = Offset(-1, -1);

  /// Side of the open document's card being shown.
  bool _openBack = false;

  /// Document whose phone-lock prompt / decryption is in progress.
  int? _busyId;

  bool get _unlocked => _names != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reload();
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

  /// Fetches the documents again; stays unlocked if it already was.
  Future<void> reload() async {
    final wasUnlocked = _unlocked;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final docs = await DirectSqlService.getWalletDocuments();
      Map<int, String>? names;
      if (wasUnlocked && docs.isNotEmpty && mounted) {
        // The key is already in memory, so this does not prompt.
        final key = await unlockEncryptionKey(context);
        if (key != null) names = await _decryptNames(key, docs);
      }
      if (!mounted) return;
      setState(() {
        _docs = docs;
        _names = names;
        _openId = null;
        _openFields = const [];
        _loading = false;
      });
    } catch (e) {
      debugPrint('[WalletDocuments] load failed: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your documents';
        _loading = false;
      });
    }
  }

  Future<Map<int, String>> _decryptNames(
      SecretKey key, List<WalletDocument> docs) async {
    final crypto = CardCryptoService.instance;
    return {
      for (final d in docs) d.id: await crypto.decryptWith(key, d.name),
    };
  }

  void _lock() => setState(() {
        _names = null;
        _openId = null;
        _openFields = const [];
      });

  /// Tap on [doc]: closes it if it is the open one; otherwise unlocks the
  /// section (phone lock, first time only) and opens it.
  Future<void> _onTap(WalletDocument doc) async {
    if (_busyId != null) return;
    if (_openId == doc.id) {
      setState(() {
        _openId = null;
        _openFields = const [];
      });
      return;
    }
    setState(() => _busyId = doc.id);
    try {
      final key = await unlockEncryptionKey(
        context,
        sampleCipherText: doc.name,
        requireFreshAuth: !_unlocked,
      );
      if (key == null || !mounted) return;
      final names = _names ?? await _decryptNames(key, _docs);

      final crypto = CardCryptoService.instance;
      final fields = [
        for (final f in await DirectSqlService.getDocumentDetails(doc.id))
          DocumentCardField(
            name: await crypto.decryptWith(key, f.name),
            value: await crypto.decryptWith(key, f.value),
            namePosition: _position(f.nameX, f.nameY),
            valuePosition: _position(f.valueX, f.valueY),
            back: f.side == DocumentSide.back,
            nameSize: f.nameSize ?? defaultNameSize,
            valueSize: f.valueSize ?? defaultValueSize,
          ),
      ]
        // Encrypted rows come back in no useful order.
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!mounted) return;
      setState(() {
        _names = names;
        _openId = doc.id;
        _openFields = fields;
        // Start on the front, unless everything is on the back.
        _openBack = fields.every((f) => f.back);
      });
    } catch (e) {
      debugPrint('[WalletDocuments] open failed: $e');
      _snack(unlockErrorMessage(e) ?? 'Could not open the document');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  static Offset _position(double? x, double? y) =>
      x == null || y == null ? _noPosition : Offset(x, y);

  /// Whether the open document [doc] has a full saved card layout.
  bool _hasCardLayout(WalletDocument doc) =>
      !doc.isPaper &&
      doc.cardWidth != null &&
      doc.cardHeight != null &&
      _openFields.isNotEmpty &&
      _openFields.every((f) =>
          f.namePosition != _noPosition && f.valuePosition != _noPosition);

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
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _message(
        Icons.error_outline,
        _error!,
        action: TextButton(onPressed: reload, child: const Text('Retry')),
      );
    }
    if (_docs.isEmpty) {
      return _message(
        Icons.folder_off_outlined,
        'No documents saved yet.\nTap Add document to save one.',
      );
    }

    return RefreshIndicator(
      onRefresh: reload,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // Bottom space so the Add button never covers the last document.
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 96),
        children: [
          Row(
            children: [
              const Text('Documents',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B))),
              const SizedBox(width: 8),
              Text('${_docs.length}',
                  style: TextStyle(fontSize: 14, color: Colors.grey.shade500)),
              const Spacer(),
              if (_unlocked)
                TextButton.icon(
                  onPressed: _lock,
                  icon: const Icon(Icons.lock_outline, size: 16),
                  label: const Text('Lock'),
                )
              else
                Text('Tap a document to unlock',
                    style:
                        TextStyle(fontSize: 12, color: Colors.grey.shade500)),
            ],
          ),
          const SizedBox(height: 14),
          for (final doc in _docs) _buildDocument(doc),
        ],
      ),
    );
  }

  Widget _buildDocument(WalletDocument doc) {
    final open = _openId == doc.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => _onTap(doc),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      doc.isPaper
                          ? Icons.description_outlined
                          : Icons.badge_outlined,
                      size: 20,
                      color: const Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _names?[doc.id] ?? '••••••••',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(doc.isPaper ? 'Paper' : 'Card',
                            style: TextStyle(
                                fontSize: 12, color: Colors.grey.shade500)),
                      ],
                    ),
                  ),
                  if (_busyId == doc.id)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      !_unlocked
                          ? Icons.lock_outline
                          : open
                              ? Icons.expand_less
                              : Icons.expand_more,
                      size: 20,
                      color: Colors.grey.shade500,
                    ),
                ],
              ),
            ),
          ),
          if (open) ...[
            Divider(height: 1, color: Colors.grey.shade200),
            if (_openFields.isEmpty)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text('No details saved for this document.',
                    style:
                        TextStyle(fontSize: 13, color: Colors.grey.shade500)),
              ),
            if (_hasCardLayout(doc))
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    // Only a card with details on both sides can be turned.
                    if (_openFields.any((f) => f.back) &&
                        _openFields.any((f) => !f.back)) ...[
                      CardSideToggle(
                        back: _openBack,
                        onChanged: (back) => setState(() => _openBack = back),
                      ),
                      const SizedBox(height: 10),
                    ],
                    DocumentCard(
                      width: doc.cardWidth!,
                      height: doc.cardHeight!,
                      color: doc.cardColor ?? defaultCardColor,
                      fields: [
                        for (final f in _openFields)
                          if (f.back == _openBack) f,
                      ],
                      onCopy: _copy,
                    ),
                    const SizedBox(height: 8),
                    Text('Long-press a value to copy it',
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade500)),
                  ],
                ),
              )
            else
              for (final f in _openFields) _buildField(f.name, f.value),
          ],
        ],
      ),
    );
  }

  Widget _buildField(String name, String value) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name.toUpperCase(),
                      style: TextStyle(
                          fontSize: 10,
                          letterSpacing: 1,
                          color: Colors.grey.shade500)),
                  const SizedBox(height: 2),
                  SelectableText(value,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1E293B))),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Copy',
              onPressed: () => _copy(name, value),
              icon: const Icon(Icons.copy_outlined, size: 18),
            ),
          ],
        ),
      );

  Widget _message(IconData icon, String text, {Widget? action}) => Center(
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
              if (action != null) action,
            ],
          ),
        ),
      );
}

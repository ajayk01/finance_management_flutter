import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../services/direct_sql_service.dart';

typedef AccountIdName = ({String id, String name});

/// Sends the ID and name of every active bank and card account to the Catalyst
/// `AccountDetails` table, so bank alert pushes carry the account ID. Starts
/// as soon as it opens. The server never overwrites or duplicates a row, so
/// syncing again only adds what is missing.
class SyncAccountsSheet extends StatefulWidget {
  const SyncAccountsSheet({super.key, this.loadAccounts = _activeAccounts});

  final Future<List<AccountIdName>> Function() loadAccounts;

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const SyncAccountsSheet(),
    );
  }

  /// Investments are left out: they get no bank alerts.
  static Future<List<AccountIdName>> _activeAccounts() async {
    final result = await DirectSqlService.getAllActiveAccounts();
    return [
      for (final a in result.bankAccounts) (id: a.id, name: a.name),
      for (final a in result.creditCardAccounts) (id: a.id, name: a.name),
    ];
  }

  @override
  State<SyncAccountsSheet> createState() => _SyncAccountsSheetState();
}

class _SyncAccountsSheetState extends State<SyncAccountsSheet> {
  bool _syncing = true;
  int _total = 0;
  int _done = 0;
  int _added = 0;
  int _alreadyThere = 0;

  /// Accounts whose ID or name is taken by a different row in Catalyst.
  final List<({String name, String reason})> _conflicts = [];

  /// Why the sync stopped before the end.
  String? _error;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _retry() {
    setState(() {
      _syncing = true;
      _total = _done = _added = _alreadyThere = 0;
      _conflicts.clear();
      _error = null;
    });
    _sync();
  }

  Future<void> _sync() async {
    String? error;
    try {
      final accounts = await widget.loadAccounts();
      if (!mounted) return;
      setState(() => _total = accounts.length);

      for (final account in accounts) {
        await _syncAccount(account);
        if (!mounted) return;
        setState(() => _done++);
      }
    } on ApiException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('[Catalyst] Account sync failed: $e');
      error = _total == 0
          ? 'Could not load the accounts in this app.'
          : 'Could not reach the server. Check your connection and try again.';
    }
    if (!mounted) return;
    setState(() {
      _syncing = false;
      _error = error;
    });
  }

  Future<void> _syncAccount(AccountIdName account) async {
    try {
      await ApiService().createAccountDetails(
        id: int.parse(account.id),
        name: account.name,
      );
      _added++;
    } on ApiException catch (e) {
      if (e.statusCode != 409) rethrow;
      // The server names the row that holds this ID; the same name means the
      // account was synced before.
      final same = 'Account ID ${account.id} already exists as "${account.name}"';
      if (_normalize(e.message) == _normalize(same)) {
        _alreadyThere++;
      } else {
        _conflicts.add((name: account.name, reason: e.message));
      }
    }
  }

  static String _normalize(String text) =>
      text.replaceAll(RegExp(r'[\s"]+'), ' ').trim().toLowerCase();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Sync Accounts to Catalyst',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 20),
            if (_syncing) ..._buildProgress() else ..._buildResult(),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildProgress() {
    return [
      LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
      const SizedBox(height: 12),
      Text(
        _total == 0 ? 'Loading accounts…' : 'Syncing $_done of $_total',
        style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
      ),
    ];
  }

  List<Widget> _buildResult() {
    return [
      Text(
        _total == 0 && _error == null
            ? 'No active bank or card accounts to sync.'
            : '$_added added, $_alreadyThere already in Catalyst',
        style: const TextStyle(fontSize: 15, color: Color(0xFF374151)),
      ),
      if (_conflicts.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          '${_conflicts.length} not synced',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Color(0xFFB45309),
          ),
        ),
        for (final conflict in _conflicts)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${conflict.name}: ${conflict.reason}',
              style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
            ),
          ),
      ],
      if (_error case final error?) ...[
        const SizedBox(height: 16),
        Text(error, style: const TextStyle(color: Color(0xFFEF4444))),
      ],
      const SizedBox(height: 24),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (_error != null)
            TextButton(onPressed: _retry, child: const Text('Try again')),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    ];
  }
}

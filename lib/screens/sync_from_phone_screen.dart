import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/device_sync_service.dart';
import '../services/mysql_service.dart';

/// Shown on the Mac: downloads the phone's data and pops with the `.sql` file,
/// or with [send], replaces the phone's data with this Mac's.
class SyncFromPhoneScreen extends StatefulWidget {
  const SyncFromPhoneScreen({super.key, this.send = false});

  final bool send;

  @override
  State<SyncFromPhoneScreen> createState() => _SyncFromPhoneScreenState();
}

class _SyncFromPhoneScreenState extends State<SyncFromPhoneScreen> {
  static const _addressKey = 'phone_sync_address';

  final _address = TextEditingController();
  final _code = TextEditingController();
  bool _connecting = false;
  bool _sent = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAddress();
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _loadAddress() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_addressKey);
    if (mounted && saved != null && _address.text.isEmpty) {
      _address.text = saved;
    }
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final address = _address.text.trim();
    if (address.isEmpty || normalizeSyncCode(_code.text).length != 8) {
      setState(() => _error =
          'Enter the IP address and the 8-character code shown on your phone.');
      return;
    }
    if (widget.send && !await _confirmSend()) return;
    setState(() {
      _connecting = true;
      _sent = false;
      _error = null;
    });
    try {
      if (widget.send) {
        await _send(address);
        return;
      }
      final target =
          File('${(await getTemporaryDirectory()).path}/phone_sync.sql');
      await downloadFromPhone(
        address: address,
        code: _code.text,
        target: target,
      );
      await _saveAddress(address);
      if (mounted) {
        Navigator.pop(context, target);
      } else {
        await target.delete();
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _saveAddress(String address) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_addressKey, address);
  }

  Future<bool> _confirmSend() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Replace your phone's data?"),
        content: const Text(
          "Everything in Finance App on your phone will be replaced with this "
          "Mac's data.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    return (confirmed ?? false) && mounted;
  }

  Future<void> _send(String address) async {
    final source = File(await MySqlService().backupDatabaseWithMysqldump(
      outputDirectoryPath: (await getTemporaryDirectory()).path,
      fileNamePrefix: 'phone_sync',
    ));
    try {
      await uploadToPhone(address: address, code: _code.text, source: source);
    } finally {
      await source.delete();
    }
    if (mounted) setState(() => _sent = true);
    await _saveAddress(address);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: Text(widget.send ? 'Send to phone' : 'Sync from phone')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'On your phone, open Finance App > Profile > Sync with Mac and tap '
            'Start. Then enter the details it shows.',
            style: TextStyle(color: Color(0xFF4B5563)),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _address,
            enabled: !_connecting,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Phone IP address',
              hintText: '192.168.1.20',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _code,
            enabled: !_connecting,
            autocorrect: false,
            textCapitalization: TextCapitalization.characters,
            onSubmitted: (_) => _connect(),
            decoration: const InputDecoration(
              labelText: 'Code',
              hintText: 'ABCD-2345',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _connecting ? null : _connect,
            icon: _connecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync_rounded),
            label: Text(widget.send
                ? (_connecting ? 'Sending to your phone...' : 'Send')
                : (_connecting ? 'Copying from your phone...' : 'Sync')),
          ),
          if (_sent) ...[
            const SizedBox(height: 16),
            const Text("Sent. Your phone now has this Mac's data."),
          ],
          if (_error case final error?) ...[
            const SizedBox(height: 16),
            Text(error, style: const TextStyle(color: Colors.redAccent)),
          ],
        ],
      ),
    );
  }
}

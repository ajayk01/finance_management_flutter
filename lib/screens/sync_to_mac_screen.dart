import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../services/app_data_cache.dart';
import '../services/device_sync_service.dart';
import '../services/journey_reminder_service.dart';
import '../services/mysql_service.dart';

/// Shown on the phone: lets the Mac app copy or replace this phone's data.
class SyncToMacScreen extends StatefulWidget {
  const SyncToMacScreen({super.key});

  @override
  State<SyncToMacScreen> createState() => _SyncToMacScreenState();
}

class _SyncToMacScreenState extends State<SyncToMacScreen> {
  DeviceSyncServer? _server;
  List<String> _addresses = const [];
  bool _busy = false;
  bool _importing = false;
  bool _imported = false;
  String? _status;

  @override
  void dispose() {
    _server?.stop();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final addresses = await DeviceSyncServer.localAddresses();
      if (addresses.isEmpty) {
        throw const DeviceSyncException('Connect this phone to Wi-Fi first.');
      }
      final server = await DeviceSyncServer.start(
        createBackup: () async => MySqlService().backupDatabaseWithMysqldump(
          outputDirectoryPath: (await getTemporaryDirectory()).path,
          fileNamePrefix: 'mac_sync',
        ),
        restoreBackup: _restore,
        onStatus: (status) {
          if (mounted) setState(() => _status = status);
        },
      );
      if (!mounted) return server.stop();
      setState(() {
        _server = server;
        _addresses = addresses;
        _status = 'Waiting for your Mac...';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not start: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore(String path) async {
    if (mounted) setState(() => _importing = true);
    try {
      final service = MySqlService();
      if (await service.hasDatabase()) {
        // One copy of the replaced data, listed in Import Backup.
        final backup = await service.backupDatabaseWithMysqldump(
          fileNamePrefix: 'before_mac_sync',
        );
        await File(backup)
            .rename('${File(backup).parent.path}/before_mac_sync.sql');
      }
      await service.importSqlBackup(path);
      await JourneyReminderService.refresh();
      AppDataCache().clear();
      _imported = true;
    } finally {
      _importing = false;
      if (mounted) setState(() {});
    }
  }

  // Screens opened before the import still show the old data.
  void _openHome() => Navigator.of(context)
      .pushNamedAndRemoveUntil('/networth', (route) => false);

  Future<void> _stop() async {
    await _server?.stop();
    if (!mounted) return;
    setState(() {
      _server = null;
      _status = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    return PopScope(
      canPop: !_importing && !_imported,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _imported && !_importing) _openHome();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Sync with Mac')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Copies data between this phone and Finance App on your Mac. Both '
              'must be on the same Wi-Fi.\n\n'
              'On your Mac, choose "Sync from phone" to copy this phone\'s data, '
              'or "Send to phone" to replace it with your Mac\'s data. Then enter '
              'the details shown here. Keep this screen open until it finishes.',
              style: TextStyle(color: Color(0xFF4B5563)),
            ),
            const SizedBox(height: 20),
            if (server != null) ...[
              _Detail(label: 'IP address', value: _addresses.join('\n')),
              _Detail(
                label: 'Code',
                value:
                    '${server.code.substring(0, 4)}-${server.code.substring(4)}',
              ),
            ],
            if (_status case final status?) ...[
              Text(status),
              const SizedBox(height: 20),
            ],
            if (_imported)
              FilledButton(
                onPressed: _importing ? null : _openHome,
                child: const Text('Done'),
              )
            else
              server == null
                  ? FilledButton.icon(
                      onPressed: _busy ? null : _start,
                      icon: const Icon(Icons.sync_rounded),
                      label: Text(_busy ? 'Starting...' : 'Start'),
                    )
                  : OutlinedButton(
                      onPressed: _importing ? null : _stop,
                      child: const Text('Stop')),
          ],
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Color(0xFF6B7280))),
          SelectableText(
            value,
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

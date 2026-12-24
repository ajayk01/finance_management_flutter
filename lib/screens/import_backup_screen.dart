import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import '../services/app_data_cache.dart';
import '../services/google_drive_backup_service.dart';
import '../services/journey_reminder_service.dart';
import '../services/mysql_service.dart';
import '../utils/platform_support.dart';
import 'drive_backups_screen.dart';
import 'sync_from_phone_screen.dart';

/// Loads a MySQL `.sql` backup into the on-device database.
class ImportBackupScreen extends StatefulWidget {
  const ImportBackupScreen({super.key, this.isFirstRun = false});

  /// Shown at startup because the device has no data yet.
  final bool isFirstRun;

  @override
  State<ImportBackupScreen> createState() => _ImportBackupScreenState();
}

class _ImportBackupScreenState extends State<ImportBackupScreen> {
  List<File> _deviceBackups = const [];
  String? _importing;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDeviceBackups();
  }

  Future<void> _loadDeviceBackups() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final files = [
        await for (final entry in directory.list())
          if (entry is File && entry.path.endsWith('.sql')) entry,
      ]..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) setState(() => _deviceBackups = files);
    } catch (error) {
      debugPrint('Unable to list device backups: $error');
    }
  }

  Future<void> _pickFile() async {
    setState(() => _error = null);
    File? copy;
    try {
      // Android has no type for .sql, so a filter would hide the backups.
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Select .sql backup',
        type: FileType.any,
      );
      if (picked == null || !mounted) return;
      if (!picked.name.toLowerCase().endsWith('.sql')) {
        setState(() => _error = '${picked.name} is not a .sql file.');
        return;
      }
      if (!await _confirm(picked.name)) return;
      setState(() => _importing = picked.name);
      // The file may be in Google Drive or another app: import a local copy.
      copy = File('${(await getTemporaryDirectory()).path}/import.sql');
      await copy.writeAsBytes(await picked.readAsBytes(), flush: true);
      await _import(copy.path, picked.name);
    } catch (error) {
      _fail(error);
    } finally {
      if (copy != null && await copy.exists()) await copy.delete();
    }
  }

  Future<void> _syncFromPhone() async {
    setState(() => _error = null);
    File? copy;
    try {
      copy = await Navigator.of(context).push<File>(
        MaterialPageRoute(builder: (_) => const SyncFromPhoneScreen()),
      );
      if (copy == null || !mounted) return;
      if (!await _confirm("your phone's data")) return;
      await _import(copy.path, "your phone's data");
    } catch (error) {
      _fail(error);
    } finally {
      if (copy != null && await copy.exists()) await copy.delete();
    }
  }

  Future<void> _pickDriveBackup() async {
    setState(() => _error = null);
    File? copy;
    try {
      final backup = await Navigator.of(context).push<DriveBackup>(
        MaterialPageRoute(builder: (_) => const DriveBackupsScreen()),
      );
      if (backup == null || !mounted) return;
      if (!await _confirm(backup.name)) return;
      setState(() => _importing = backup.name);
      copy = File('${(await getTemporaryDirectory()).path}/drive_import.sql');
      await copy.parent.create(recursive: true);
      await GoogleDriveBackupService.instance.downloadBackup(backup, copy);
      await _import(copy.path, backup.name);
    } catch (error) {
      _fail(error);
    } finally {
      if (copy != null && await copy.exists()) await copy.delete();
    }
  }

  Future<void> _importDeviceBackup(File file) async {
    setState(() => _error = null);
    final name = file.uri.pathSegments.last;
    try {
      if (!await _confirm(name)) return;
      await _import(file.path, name);
    } catch (error) {
      _fail(error);
    }
  }

  void _fail(Object error) {
    if (!mounted) return;
    setState(() {
      _importing = null;
      _error = 'Import failed. Your existing data was not changed.\n$error';
    });
  }

  /// Asks before replacing data; there is nothing to lose on a new device.
  Future<bool> _confirm(String name) async {
    if (!await MySqlService().hasDatabase()) return mounted;
    if (!mounted) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace all data?'),
        content: Text(
          'Everything on this device will be replaced with "$name". '
          'Changes made after that backup will be lost.\n\n'
          'To keep them, run a backup first from Backup Schedule.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return (confirmed ?? false) && mounted;
  }

  Future<void> _import(String path, String name) async {
    setState(() => _importing = name);
    final summary = await MySqlService().importSqlBackup(path);
    await JourneyReminderService.refresh();
    AppDataCache().clear();
    if (!mounted) return;
    setState(() => _importing = null);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Backup imported'),
        content: SingleChildScrollView(
          child: Text([
            '${summary.tables} tables, ${summary.rows} rows and '
                '${summary.triggers} triggers.',
            ...summary.warnings,
          ].join('\n\n')),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    // Open screens still show the old data.
    if (mounted) _openHome();
  }

  void _openHome() => Navigator.of(context)
      .pushNamedAndRemoveUntil('/networth', (route) => false);

  @override
  Widget build(BuildContext context) {
    final importing = _importing;
    return PopScope(
      canPop: importing == null,
      child: Scaffold(
        appBar: AppBar(title: const Text('Import Backup')),
        body: importing != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text('Importing $importing...'),
                  ],
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    widget.isFirstRun
                        ? 'Your data is now stored on this device. Import a '
                            '.sql backup of your MySQL database to get started.'
                        : 'Replace the data on this device with a .sql backup.',
                    style: const TextStyle(color: Color(0xFF4B5563)),
                  ),
                  const SizedBox(height: 16),
                  if (PlatformSupport.syncFromPhone) ...[
                    FilledButton.icon(
                      onPressed: _syncFromPhone,
                      icon: const Icon(Icons.phonelink_rounded),
                      label: const Text('Sync from phone'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (PlatformSupport.restoreFromDrive) ...[
                    OutlinedButton.icon(
                      onPressed: _pickDriveBackup,
                      icon: const Icon(Icons.cloud_download_outlined),
                      label: const Text('Restore from Google Drive'),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('Choose .sql file'),
                    ),
                  ] else
                    FilledButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('Choose .sql file'),
                    ),
                  if (widget.isFirstRun)
                    TextButton(
                      onPressed: _openHome,
                      child: const Text('Not now'),
                    ),
                  if (_error case final error?) ...[
                    const SizedBox(height: 16),
                    Text(error, style: const TextStyle(color: Colors.redAccent)),
                  ],
                  if (_deviceBackups.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    const Text(
                      'Backups on this device',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    for (final file in _deviceBackups)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.storage_outlined),
                        title: Text(DateFormat('EEE, dd MMM yyyy • hh:mm a')
                            .format(file.lastModifiedSync())),
                        subtitle: Text(
                          '${(file.lengthSync() / 1024).ceil()} KB',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _importDeviceBackup(file),
                      ),
                  ],
                ],
              ),
      ),
    );
  }
}

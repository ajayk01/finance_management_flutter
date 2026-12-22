import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../services/backup_scheduler_service.dart';
import '../services/google_drive_backup_service.dart';

/// Lists backups that exist on this device but are not yet on Google Drive.
class PendingBackupsScreen extends StatefulWidget {
  const PendingBackupsScreen({super.key});

  @override
  State<PendingBackupsScreen> createState() => _PendingBackupsScreenState();
}

class _PendingBackupsScreenState extends State<PendingBackupsScreen> {
  late Future<List<PendingBackup>> _backups;
  bool _uploading = false;
  String? _uploadingPath;

  @override
  void initState() {
    super.initState();
    _backups = BackupSchedulerService.instance.loadPendingBackups();
  }

  Future<void> _refresh() async {
    final backups = BackupSchedulerService.instance.loadPendingBackups();
    setState(() {
      _backups = backups;
    });
    try {
      await backups;
    } catch (_) {
      // The FutureBuilder displays the error.
    }
  }

  Future<void> _upload(List<PendingBackup> backups) async {
    if (_uploading) {
      return;
    }
    setState(() => _uploading = true);

    var uploaded = 0;
    String message;
    try {
      await GoogleDriveBackupService.instance.authorizeInteractive();
      for (final backup in backups) {
        if (!mounted) {
          return;
        }
        setState(() => _uploadingPath = backup.path);
        await BackupSchedulerService.instance.uploadPendingBackup(backup.path);
        uploaded += 1;
      }
      message = uploaded == 1
          ? 'Backup uploaded to Google Drive'
          : '$uploaded backups uploaded to Google Drive';
    } catch (error) {
      message = _uploadErrorMessage(error);
      if (uploaded > 0) {
        message = '$uploaded of ${backups.length} uploaded. $message';
      }
    }

    if (!mounted) {
      return;
    }
    await _refresh();
    if (!mounted) {
      return;
    }
    setState(() {
      _uploading = false;
      _uploadingPath = null;
    });
    _showMessage(message);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _uploadErrorMessage(Object error) {
    if (error is TimeoutException) {
      return 'The upload timed out. Please try again.';
    }
    if (error is SocketException || error is http.ClientException) {
      return 'Could not reach Google Drive. Check your connection.';
    }
    if (error is StateError) {
      return error.message;
    }
    return 'Upload failed: $error';
  }

  @override
  Widget build(BuildContext context) {
    // Leaving mid-upload would allow the same file to be uploaded twice.
    return PopScope(
      canPop: !_uploading,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _showMessage('Please wait for the upload to finish.');
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Not Uploaded Backups')),
        body: FutureBuilder<List<PendingBackup>>(
          future: _backups,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done &&
                !snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            // Oldest first, matching the order of automatic uploads.
            final uploadable = (snapshot.data ?? const <PendingBackup>[])
                .where((backup) => backup.exists)
                .toList()
                .reversed
                .toList();
            return Column(
              children: [
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: _buildList(snapshot),
                  ),
                ),
                if (uploadable.isNotEmpty) _buildUploadAllButton(uploadable),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildUploadAllButton(List<PendingBackup> uploadable) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _uploading ? null : () => _upload(uploadable),
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(
              _uploading
                  ? 'Uploading...'
                  : 'Upload all (${uploadable.length})',
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUploadAction(PendingBackup backup) {
    if (_uploadingPath == backup.path) {
      return const SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return IconButton(
      tooltip: 'Upload to Google Drive',
      onPressed: _uploading ? null : () => _upload([backup]),
      icon: const Icon(Icons.cloud_upload_outlined),
    );
  }

  Widget _buildList(AsyncSnapshot<List<PendingBackup>> snapshot) {
    final backups = snapshot.data ?? const <PendingBackup>[];
    if (snapshot.hasError || backups.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(32, 120, 32, 32),
        children: [
          Icon(
            snapshot.hasError
                ? Icons.error_outline_rounded
                : Icons.cloud_done_outlined,
            size: 48,
            color: const Color(0xFF9CA3AF),
          ),
          const SizedBox(height: 16),
          Text(
            snapshot.hasError
                ? 'Could not load backups: ${snapshot.error}'
                : 'No backups are waiting to be uploaded.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFF4B5563)),
          ),
        ],
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(20),
      itemCount: backups.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) => _buildBackupCard(backups[index]),
    );
  }

  Widget _buildBackupCard(PendingBackup backup) {
    final modifiedAt = backup.modifiedAt;
    final details = backup.exists
        ? [
            if (modifiedAt != null)
              DateFormat('dd MMM yyyy • hh:mm a').format(modifiedAt),
            _formatSize(backup.sizeBytes),
          ].join(' • ')
        : 'File is no longer on this device';

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: ListTile(
        enabled: backup.exists,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: Icon(
          backup.exists
              ? Icons.description_outlined
              : Icons.warning_amber_rounded,
        ),
        title: Text(
          backup.name,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(details),
        trailing: backup.exists ? _buildUploadAction(backup) : null,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => _BackupFileViewScreen(backup: backup),
          ),
        ),
      ),
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) {
      return '$bytes B';
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Read-only view of the start of a backup file.
class _BackupFileViewScreen extends StatefulWidget {
  const _BackupFileViewScreen({required this.backup});

  final PendingBackup backup;

  @override
  State<_BackupFileViewScreen> createState() => _BackupFileViewScreenState();
}

class _BackupFileViewScreenState extends State<_BackupFileViewScreen> {
  // Dumps can be large, so only the start of the file is held in memory.
  static const _maxLines = 5000;

  late final Future<List<String>> _lines = _readLines();

  Future<List<String>> _readLines() {
    return File(widget.backup.path)
        .openRead()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .take(_maxLines + 1)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.backup.name, style: const TextStyle(fontSize: 14)),
      ),
      body: FutureBuilder<List<String>>(
        future: _lines,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'Could not read this backup: ${snapshot.error}',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          final lines = snapshot.data;
          if (lines == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (lines.isEmpty) {
            return const Center(child: Text('This backup file is empty.'));
          }

          final truncated = lines.length > _maxLines;
          return Column(
            children: [
              if (truncated)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFEF3C7),
                  padding: const EdgeInsets.all(12),
                  child: const Text(
                    'Showing the first $_maxLines lines of this file.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF92400E)),
                  ),
                ),
              Expanded(
                child: SelectionArea(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: truncated ? _maxLines : lines.length,
                    itemBuilder: (_, index) => Text(
                      lines[index],
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

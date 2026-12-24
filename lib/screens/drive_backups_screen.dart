import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/desktop_google_auth.dart';
import '../services/google_drive_backup_service.dart';

/// Lists the backups in Google Drive and pops with the chosen [DriveBackup].
class DriveBackupsScreen extends StatefulWidget {
  const DriveBackupsScreen({super.key});

  @override
  State<DriveBackupsScreen> createState() => _DriveBackupsScreenState();
}

class _DriveBackupsScreenState extends State<DriveBackupsScreen> {
  /// Null while Google sign-in is not set up.
  Future<List<DriveBackup>>? _backups;

  @override
  void initState() {
    super.initState();
    if (DesktopGoogleAuth.instance.isConfigured) {
      _load(GoogleDriveBackupService.instance.listBackups);
    }
  }

  void _load(Future<List<DriveBackup>> Function() load) {
    // An error can arrive before FutureBuilder listens, which would make it an
    // unhandled exception. FutureBuilder still receives and shows it.
    _backups = load()..ignore();
  }

  @override
  void dispose() {
    DesktopGoogleAuth.instance.cancelSignIn();
    super.dispose();
  }

  void _reload() =>
      setState(() => _load(GoogleDriveBackupService.instance.listBackups));

  void _switchAccount() => setState(() => _load(() async {
        await DesktopGoogleAuth.instance.signOut();
        return GoogleDriveBackupService.instance.listBackups();
      }));

  @override
  Widget build(BuildContext context) {
    if (_backups == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Google Drive Backups')),
        body: const _Message(
          leading: Icon(Icons.settings_outlined, size: 40),
          text: 'Google Drive is not set up yet.\n\n'
              'Add GOOGLE_DESKTOP_CLIENT_ID and GOOGLE_DESKTOP_CLIENT_SECRET '
              'to .env, then rebuild the app. See the README for the steps.\n\n'
              'Until then, go back and use "Choose .sql file".',
        ),
      );
    }
    return FutureBuilder<List<DriveBackup>>(
      future: _backups,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Google Drive Backups'),
            actions: [
              IconButton(
                tooltip: 'Refresh',
                onPressed: loading ? null : _reload,
                icon: const Icon(Icons.refresh_rounded),
              ),
              IconButton(
                tooltip: 'Use another Google account',
                onPressed: loading ? null : _switchAccount,
                icon: const Icon(Icons.switch_account_outlined),
              ),
            ],
          ),
          body: loading
              ? const _Message(
                  leading: CircularProgressIndicator(),
                  text: 'Loading your backups...\n'
                      'If your browser opens, sign in to Google there.',
                )
              : snapshot.hasError
                  ? _Message(
                      leading: const Icon(Icons.cloud_off_outlined, size: 40),
                      text: _errorText(snapshot.error!),
                      onRetry: _reload,
                    )
                  : snapshot.data!.isEmpty
                      ? _Message(
                          leading: const Icon(Icons.cloud_queue, size: 40),
                          text: 'No backups found in this Google account.\n'
                              'Only backups uploaded by this app are listed.',
                          onRetry: _reload,
                        )
                      : _buildList(snapshot.data!),
        );
      },
    );
  }

  String _errorText(Object error) => switch (error) {
        StateError(:final message) => message,
        _ => '$error',
      };

  Widget _buildList(List<DriveBackup> backups) {
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: backups.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final backup = backups[index];
        return ListTile(
          leading: const Icon(Icons.cloud_download_outlined),
          title: Text(DateFormat('EEE, dd MMM yyyy • hh:mm a')
              .format(backup.createdAt)),
          subtitle: Text(
            '${index == 0 ? 'Latest • ' : ''}'
            '${(backup.sizeBytes / 1024).ceil()} KB • ${backup.name}',
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.pop(context, backup),
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.leading, required this.text, this.onRetry});

  final Widget leading;
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading,
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ],
        ),
      ),
    );
  }
}

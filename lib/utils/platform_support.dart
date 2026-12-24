import 'dart:io';

/// What the current platform can do, so desktop builds skip mobile features.
abstract final class PlatformSupport {
  /// Push and local notifications are only used on phones.
  static final bool notifications = Platform.isAndroid || Platform.isIOS;

  /// Scheduled backups rely on android_alarm_manager_plus, which has no
  /// implementation for any other platform, iOS included.
  static final bool scheduledBackups = Platform.isAndroid;

  /// Restoring a Google Drive backup is offered in the Mac app.
  static final bool restoreFromDrive = Platform.isMacOS;

  /// The Mac copies data over Wi-Fi from a phone.
  static final bool syncFromPhone = Platform.isMacOS;
  static final bool syncToMac = Platform.isAndroid || Platform.isIOS;
}

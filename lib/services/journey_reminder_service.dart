import 'dart:convert';
import 'dart:ui';

import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import '../utils/platform_support.dart';
import 'direct_sql_service.dart';
import 'irctc_booking_notification.dart';
import 'notification_service.dart';

@pragma('vm:entry-point')
Future<void> journeyReminderAlarmCallback() async {
  DartPluginRegistrant.ensureInitialized();
  await JourneyReminderService.refresh();
}

/// Sticky notification with the PNR, train, coach and seat, shown from
/// [leadTime] before a train departs until [keepAfterDeparture] after it.
///
/// Only one alarm is ever pending: the next journey's. When it fires,
/// [refresh] shows what is due from the saved bookings and sets the next one.
/// Android only, like the alarm plugin (and iOS has no sticky notifications).
class JourneyReminderService {
  JourneyReminderService._();

  static const leadTime = Duration(hours: 1);

  /// Kept a little past departure, for finding the seat on a late train.
  static const keepAfterDeparture = Duration(minutes: 30);

  static const _alarmId = 700300;
  static const _channelId = 'train_journey_channel';
  static const _channelName = 'Train Journey';
  static const _channelDescription =
      'Seat details, shown from one hour before the train departs.';

  static final _notifications = FlutterLocalNotificationsPlugin();

  /// Brings the notifications and the alarm in line with the saved bookings.
  /// Call after any change to them. Never throws.
  static Future<void> refresh() async {
    if (!PlatformSupport.scheduledBackups) return;
    try {
      final now = DateTime.now();
      final bookings = await DirectSqlService.getIrctcBookings();

      // Set the alarm first, so a notification failure can't lose it.
      final next = nextReminderAt(bookings, now);
      if (next == null) {
        await AndroidAlarmManager.cancel(_alarmId);
      } else {
        await AndroidAlarmManager.oneShotAt(
          next,
          _alarmId,
          journeyReminderAlarmCallback,
          exact: true,
          wakeup: true,
          allowWhileIdle: true,
          rescheduleOnReboot: true,
        );
      }

      await NotificationService.instance.setupLocalNotifications();
      final due = {for (final b in dueBookings(bookings, now)) _idFor(b): b};
      // Clears tickets cancelled, deleted or rescheduled since being shown.
      for (final n in await _notifications.getActiveNotifications()) {
        final id = n.id;
        if (id != null && n.channelId == _channelId && !due.containsKey(id)) {
          await _notifications.cancel(id);
        }
      }
      for (final entry in due.entries) {
        await _show(entry.key, entry.value, now);
      }
    } catch (e) {
      debugPrint('[JourneyReminder] refresh failed: $e');
    }
  }

  /// Live tickets whose reminder should be on screen at [now].
  @visibleForTesting
  static List<IrctcBooking> dueBookings(
          List<IrctcBooking> bookings, DateTime now) =>
      bookings.where((b) {
        final departure = b.departureTime;
        return departure != null &&
            !b.isCancelled &&
            !now.isBefore(departure.subtract(leadTime)) &&
            now.isBefore(departure.add(keepAfterDeparture));
      }).toList();

  /// When the next reminder that is not yet due should appear.
  @visibleForTesting
  static DateTime? nextReminderAt(List<IrctcBooking> bookings, DateTime now) {
    final times = [
      for (final b in bookings)
        if (b.departureTime != null && !b.isCancelled)
          b.departureTime!.subtract(leadTime),
    ].where((t) => t.isAfter(now)).toList()
      ..sort();
    return times.isEmpty ? null : times.first;
  }

  /// "12671 Nilgiri Express · 9:05 PM".
  @visibleForTesting
  static String titleFor(IrctcBooking b) => [
        if (b.trainTitle.isNotEmpty) b.trainTitle else 'Train journey',
        DateFormat('h:mm a').format(b.departureTime!),
      ].join(' · ');

  /// PNR, then one line per travelling passenger.
  @visibleForTesting
  static List<String> linesFor(IrctcBooking b) => [
        'PNR ${b.pnr}',
        for (final p in b.passengers)
          if (!p.isCancelled) _seatLabel(p),
      ];

  /// "Coach S8 · Seat 40 (Lower)", or "Waiting List WL 12" without a coach.
  static String _seatLabel(PnrPassenger p) {
    final coach = p.coach?.trim() ?? '';
    final seat = p.seatNumber?.trim() ?? '';
    if (coach.isEmpty || seat.isEmpty) return p.statusLabel;
    final berth = p.berthTypeLabel;
    return 'Coach $coach · Seat $seat${berth == null ? '' : ' ($berth)'}';
  }

  /// Stable per PNR, and clear of the other notification ids in the app.
  static int _idFor(IrctcBooking b) =>
      710000000 + (int.tryParse(b.pnr) ?? b.pnr.hashCode) % 1000000;

  static Future<void> _show(int id, IrctcBooking b, DateTime now) {
    final lines = linesFor(b);
    return _notifications.show(
      id,
      titleFor(b),
      lines.join(' · '),
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          icon: '@drawable/ic_notification',
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          timeoutAfter: b.departureTime!
              .add(keepAfterDeparture)
              .difference(now)
              .inMilliseconds,
          styleInformation: BigTextStyleInformation(lines.join('\n')),
        ),
      ),
      payload: jsonEncode({
        'type': IrctcBookingNotification.journeyType,
        'pnr': b.pnr,
      }),
    );
  }
}

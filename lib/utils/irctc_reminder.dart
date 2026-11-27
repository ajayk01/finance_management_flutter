import 'package:intl/intl.dart';

import '../screens/irctc_booking_date_screen.dart';
import '../services/google_calendar_service.dart';

/// Which IRCTC booking window a ticket reminder is for.
enum IrctcTicketKind {
  /// General quota: opens [IrctcBookingDateScreen.advanceReservationDays]
  /// days before the journey at 8:00 AM.
  normal('Normal'),

  /// Tatkal, AC classes: opens the day before the journey at 10:00 AM.
  tatkalAc('Tatkal (AC)'),

  /// Tatkal, non-AC classes: opens the day before the journey at 11:00 AM.
  tatkalNonAc('Tatkal (Non-AC)');

  const IrctcTicketKind(this.label);
  final String label;

  bool get isTatkal => this != normal;

  /// When booking opens for [journeyDate].
  DateTime opensAt(DateTime journeyDate) => switch (this) {
        normal => IrctcBookingDateScreen.bookingOpensOn(journeyDate),
        tatkalAc => DateTime(
            journeyDate.year, journeyDate.month, journeyDate.day - 1, 10),
        tatkalNonAc => DateTime(
            journeyDate.year, journeyDate.month, journeyDate.day - 1, 11),
      };

  /// The notification time: 6:00 PM on the day before booking opens.
  DateTime notifyAt(DateTime journeyDate) {
    final opens = opensAt(journeyDate);
    return DateTime(opens.year, opens.month, opens.day - 1, 18);
  }
}

/// Adds an "IRCTC booking opens" event for [journeyDate] to Google Calendar
/// at the time [kind] opens, notifying at 6:00 PM the day before and
/// 10 minutes before booking opens.
Future<void> addIrctcTicketReminder(
  DateTime journeyDate, {
  IrctcTicketKind kind = IrctcTicketKind.normal,
  String? note,
}) {
  final opens = kind.opensAt(journeyDate);
  final journey = DateFormat('EEE, dd MMM yyyy').format(journeyDate);
  final opensText = DateFormat('h:mm a').format(opens);
  return GoogleCalendarService.instance.addEvent(
    title: kind.isTatkal
        ? 'IRCTC ${kind.label} booking opens · journey $journey'
        : 'IRCTC booking opens · journey $journey',
    description: [
      if (note != null && note.trim().isNotEmpty) note.trim(),
      'Book ${kind.label.toLowerCase()} train ticket for journey on $journey.',
      'Booking opens at $opensText. https://www.irctc.co.in',
    ].join('\n'),
    start: opens,
    duration: const Duration(minutes: 30),
    popupReminders: [
      opens.difference(kind.notifyAt(journeyDate)),
      const Duration(minutes: 10),
    ],
    type: ReminderType.irctcTicket,
  );
}

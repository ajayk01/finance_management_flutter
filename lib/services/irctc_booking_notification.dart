import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../models/models.dart';
import 'direct_sql_service.dart';

/// Handles the `IRCTC_BOOKING` push sent when a ticket is booked: saves it to
/// IRCTCPNRDetails / PNRDetails when one of the passengers is the user.
class IrctcBookingNotification {
  IrctcBookingNotification._();

  /// `data.type` of the "ticket booked" push.
  static const bookedType = 'IRCTC_BOOKING';

  /// `type` in the payload of the local "details added" notification.
  static const addedType = 'IRCTC_BOOKING_ADDED';

  /// `type` in the payload of the sticky pre-departure notification.
  static const journeyType = 'IRCTC_JOURNEY';

  /// Only bookings with a passenger whose name contains this are saved.
  static const ownerName = 'ajay';

  static bool isBookingData(Map<String, dynamic> data) =>
      data['type'] == bookedType ||
      data['type'] == addedType ||
      data['type'] == journeyType;

  /// Saves the booking in [data]. Returns it when a new row was added; null
  /// when the PNR already exists, no passenger matches, or data is invalid.
  static Future<IrctcBooking?> saveIfNew(Map<String, dynamic> data) async {
    final booking = parse(data);
    if (booking == null) {
      debugPrint('[IRCTC] Could not parse booking push: $data');
      return null;
    }
    final mine = booking.passengers
        .any((p) => p.name.toLowerCase().contains(ownerName));
    if (!mine) {
      debugPrint('[IRCTC] PNR ${booking.pnr}: no passenger named $ownerName');
      return null;
    }
    if (await DirectSqlService.irctcBookingExists(booking.pnr)) {
      debugPrint('[IRCTC] PNR ${booking.pnr} already saved; skipping');
      return null;
    }
    await DirectSqlService.saveIrctcBooking(booking);
    debugPrint('[IRCTC] PNR ${booking.pnr} saved');
    return booking;
  }

  /// Why [saveIfNew] would not save the booking in [data] on its own, or null
  /// when nothing in the data prevents it.
  static String? skipReason(Map<String, dynamic> data) {
    final booking = parse(data);
    if (booking == null) return 'the notification had no PNR';
    if (booking.passengers.isEmpty) {
      return 'the notification had no passenger list';
    }
    final mine = booking.passengers
        .any((p) => p.name.toLowerCase().contains(ownerName));
    if (!mine) {
      final names = booking.passengers.map((p) => p.name).join(', ');
      return 'no passenger named "$ownerName" (passengers: $names)';
    }
    return null;
  }

  static IrctcBooking? parse(Map<String, dynamic> data) {
    final pnr = data['pnr']?.toString().trim() ?? '';
    if (pnr.isEmpty) return null;

    String? text(String key) {
      final v = data[key]?.toString().trim() ?? '';
      return v.isEmpty ? null : v;
    }

    final passengers = <PnrPassenger>[];
    final rawPassengers = data['passengers'];
    try {
      final list = rawPassengers is String
          ? jsonDecode(rawPassengers) as List<dynamic>
          : (rawPassengers as List<dynamic>? ?? const []);
      for (var i = 0; i < list.length; i++) {
        final p = Map<String, dynamic>.from(list[i] as Map);
        String? field(String k) {
          final v = p[k]?.toString().trim() ?? '';
          return v.isEmpty ? null : v;
        }

        passengers.add(PnrPassenger(
          id: '$i',
          name: field('name') ?? '',
          status: field('status') ?? 'UNKNOWN',
          coach: field('coach'),
          seatNumber: field('berth') ?? field('seat'),
          berthType: (field('berthCode') ?? field('berthType'))?.toUpperCase(),
        ));
      }
    } catch (e) {
      debugPrint('[IRCTC] Bad passengers JSON for PNR $pnr: $e');
    }

    return IrctcBooking(
      pnr: pnr,
      bookingDate: _parseDate(text('bookedAt')),
      journeyDate: _parseDate(text('journeyDate')),
      trainNo: int.tryParse(text('trainNumber') ?? ''),
      trainName: text('trainName'),
      departureStation: text('boardingAt') ?? text('fromCode') ?? text('fromStation'),
      departureTime: _parseDate(text('departure')),
      arrivalStation: text('toCode') ?? text('toStation'),
      arrivalTime: _parseDate(text('arrival')),
      passengers: passengers,
    );
  }

  static final _formats = [
    DateFormat('dd-MMM-yyyy hh:mm:ss a', 'en_US'),
    DateFormat('dd-MMM-yyyy HH:mm', 'en_US'),
    DateFormat('dd-MMM-yyyy', 'en_US'),
  ];

  /// "27-Nov-2026", "27-Nov-2026 23:00", "26-Nov-2026 11:01:34 am".
  static DateTime? _parseDate(String? value) {
    if (value == null) return null;
    // intl only parses upper-case AM/PM.
    final normalized = value.replaceAllMapped(
      RegExp(r'\b(am|pm)\b', caseSensitive: false),
      (m) => m[0]!.toUpperCase(),
    );
    for (final f in _formats) {
      try {
        return f.parseStrict(normalized);
      } on FormatException {
        // Try the next format.
      }
    }
    return null;
  }
}

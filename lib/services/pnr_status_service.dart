import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/models.dart';

/// Live PNR status from the ConfirmTkt web API.
///
/// The API does not return passenger names, so fetched passengers have
/// placeholder names; use [mergeWithExisting] to keep the saved ones.
class PnrStatusService {
  static const _timeout = Duration(seconds: 20);

  static Future<IrctcBooking> fetch(String pnr) async {
    final trimmed = pnr.trim();
    if (trimmed.isEmpty) throw ArgumentError('PNR is required');

    final uri = Uri.parse(
      'https://cttrainsapi.confirmtkt.com/api/v2/ctpro/mweb/'
      '${Uri.encodeComponent(trimmed)}',
    ).replace(queryParameters: {
      'querysource': 'ct-web',
      'locale': 'en',
      'getHighChanceText': 'false',
      'livePnr': 'false',
    });

    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(
              {'proPlanName': 'CP1', 'emailId': '', 'tempToken': ''}),
        )
        .timeout(_timeout);

    if (response.statusCode != 200) {
      throw PnrStatusException(
          'PNR service returned HTTP ${response.statusCode}');
    }

    final decoded = jsonDecode(response.body);
    final data = decoded is Map ? decoded['data'] : null;
    final pnrResponse = data is Map ? data['pnrResponse'] : null;
    if (pnrResponse is! Map) {
      throw PnrStatusException('No details found for PNR $trimmed');
    }
    final error = pnrResponse['error'];
    final errorCode = pnrResponse['errorCode'];
    if ((error != null && error.toString().trim().isNotEmpty) ||
        (errorCode is num && errorCode != 0)) {
      throw PnrStatusException(
        error?.toString().trim().isNotEmpty == true
            ? error.toString()
            : 'PNR lookup failed (code $errorCode)',
      );
    }

    return parseResponse(trimmed, Map<String, dynamic>.from(pnrResponse));
  }

  /// Maps the `pnrResponse` object to a booking (public for tests).
  static IrctcBooking parseResponse(String pnr, Map<String, dynamic> r) {
    String? text(dynamic v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    final passengers = <PnrPassenger>[];
    final rawPassengers = r['passengerStatus'];
    if (rawPassengers is List) {
      for (var i = 0; i < rawPassengers.length; i++) {
        final p = rawPassengers[i];
        if (p is! Map) continue;
        final number =
            (p['number'] is num) ? (p['number'] as num).toInt() : i + 1;
        passengers.add(_parsePassenger(number, Map<String, dynamic>.from(p)));
      }
    }

    final sourceDate = _parseDate(text(r['sourceDoj']) ?? text(r['doj']));
    final destinationDate = _parseDate(text(r['destinationDoj'])) ?? sourceDate;

    return IrctcBooking(
      pnr: text(r['pnr']) ?? pnr,
      bookingDate: _parseDate(text(r['bookingDate'])),
      journeyDate: _parseDate(text(r['doj'])) ?? sourceDate,
      trainNo: int.tryParse(text(r['trainNo']) ?? ''),
      trainName: text(r['trainName']),
      // Where the passenger actually boards / gets off.
      departureStation: text(r['boardingPoint']) ?? text(r['from']),
      departureTime: _withTime(sourceDate, text(r['departureTime'])),
      arrivalStation: text(r['reservationUpto']) ?? text(r['to']),
      arrivalTime: _withTime(destinationDate, text(r['arrivalTime'])),
      chartPrepared: r['chartPrepared'] == true ||
          r['chartPrepared']?.toString().toLowerCase() == 'true',
      passengers: passengers,
    );
  }

  /// Maps currentStatus fields to STATUS / COACH / SEAT_NUMBER:
  /// "CNF S8 40" -> CNF, S8, 40;  "GNWL 23" -> GNWL, null, 23.
  static PnrPassenger _parsePassenger(int number, Map<String, dynamic> p) {
    String clean(dynamic v) => v?.toString().trim() ?? '';

    final rawStatus = clean(p['currentStatus']).isNotEmpty
        ? clean(p['currentStatus'])
        : clean(p['bookingStatus']);
    final tokens = rawStatus.split(RegExp(r'[\s/,]+'))
      ..removeWhere((t) => t.isEmpty);

    var status = clean(p['currentStatusNew']).toUpperCase();
    if (status.isEmpty && tokens.isNotEmpty)
      status = tokens.first.toUpperCase();
    if (status == 'CONFIRMED') status = 'CNF';
    if (status == 'CANCELLED') status = 'CAN';

    final coach = clean(p['currentCoachId']);
    var seat = clean(p['currentBerthNo']);
    if (seat.isEmpty || seat == '0') {
      // Waitlist / RAC: the number after the status code, e.g. "WL 12".
      seat = tokens.length > 1
          ? tokens.last
          : clean(p['currentStatusIndex']).replaceAll(RegExp(r'^0$'), '');
    }

    // Only meaningful once a berth is allotted (empty / "0" for WL).
    var berthType = clean(p['currentBerthCode']).toUpperCase();
    if (berthType == '0' || berthType == 'NULL') berthType = '';

    return PnrPassenger(
      id: '',
      name: 'Passenger $number',
      status: status.isEmpty ? 'UNKNOWN' : status,
      coach: coach.isEmpty ? null : coach,
      seatNumber: seat.isEmpty ? null : seat,
      berthType: berthType.isEmpty ? null : berthType,
    );
  }

  /// "27-11-2026" -> DateTime(2026, 11, 27).
  static DateTime? _parseDate(String? ddmmyyyy) {
    if (ddmmyyyy == null) return null;
    final parts = ddmmyyyy.split('-');
    if (parts.length != 3) return null;
    final d = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final y = int.tryParse(parts[2]);
    if (d == null || m == null || y == null) return null;
    return DateTime(y, m, d);
  }

  /// date + "23:00".
  static DateTime? _withTime(DateTime? date, String? hhmm) {
    if (date == null) return null;
    final parts = (hhmm ?? '').split(':');
    final h = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
    final min = parts.length > 1 ? int.tryParse(parts[1]) : null;
    if (h == null || min == null) return date;
    return DateTime(date.year, date.month, date.day, h, min);
  }

  /// Fetched journey/status data, keeping what the API doesn't know:
  /// passenger names (matched by position), purpose and expense link.
  static IrctcBooking mergeWithExisting(
    IrctcBooking fetched,
    IrctcBooking? existing,
  ) {
    final existingPassengers = existing?.passengers ?? const <PnrPassenger>[];
    return IrctcBooking(
      pnr: fetched.pnr,
      purpose: existing?.purpose,
      bookingDate: fetched.bookingDate ?? existing?.bookingDate,
      journeyDate: fetched.journeyDate ?? existing?.journeyDate,
      expenseTransactionId: existing?.expenseTransactionId,
      trainNo: fetched.trainNo ?? existing?.trainNo,
      trainName: fetched.trainName ?? existing?.trainName,
      departureStation: fetched.departureStation ?? existing?.departureStation,
      departureTime: fetched.departureTime ?? existing?.departureTime,
      arrivalStation: fetched.arrivalStation ?? existing?.arrivalStation,
      arrivalTime: fetched.arrivalTime ?? existing?.arrivalTime,
      chartPrepared: fetched.chartPrepared,
      passengers: [
        for (var i = 0; i < fetched.passengers.length; i++)
          PnrPassenger(
            id: '',
            name: i < existingPassengers.length &&
                    existingPassengers[i].name.trim().isNotEmpty
                ? existingPassengers[i].name
                : fetched.passengers[i].name,
            status: fetched.passengers[i].status,
            coach: fetched.passengers[i].coach,
            seatNumber: fetched.passengers[i].seatNumber,
            berthType: fetched.passengers[i].berthType,
          ),
      ],
    );
  }
}

class PnrStatusException implements Exception {
  PnrStatusException(this.message);
  final String message;

  @override
  String toString() => message;
}

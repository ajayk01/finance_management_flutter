import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// IRCTC Ticket Booking Date Calculator: pick a journey date and see when
/// reservations open for it.
class IrctcBookingDateScreen extends StatefulWidget {
  const IrctcBookingDateScreen({super.key});

  /// IRCTC Advance Reservation Period, excluding the date of journey.
  static const advanceReservationDays = 60;

  /// General quota opens at 08:00 on the opening day.
  static const openingHour = 8;

  /// The day general booking opens for [journeyDate].
  static DateTime bookingOpensOn(DateTime journeyDate) => DateTime(
        journeyDate.year,
        journeyDate.month,
        journeyDate.day - advanceReservationDays,
        openingHour,
      );

  @override
  State<IrctcBookingDateScreen> createState() => _IrctcBookingDateScreenState();
}

class _IrctcBookingDateScreenState extends State<IrctcBookingDateScreen> {
  static const _accent = Color(0xFFB82D2D);
  static const _text = Color(0xFF1E293B);
  static const _muted = Color(0xFF64748B);

  DateTime? _journeyDate;

  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(DateTime.now());
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      appBar: AppBar(
        title: const Text('IRCTC Booking Date Calculator'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Text(
                    'Select your journey date',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: _text,
                    ),
                  ),
                ),
                Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: Theme.of(context)
                        .colorScheme
                        .copyWith(primary: _accent),
                  ),
                  child: CalendarDatePicker(
                    initialDate: _journeyDate,
                    currentDate: today,
                    firstDate: DateTime(today.year - 1),
                    lastDate: DateTime(today.year + 2, 12, 31),
                    onDateChanged: (d) => setState(() => _journeyDate = d),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _buildResult(today),
        ],
      ),
    );
  }

  Widget _buildResult(DateTime today) {
    final journey = _journeyDate;
    if (journey == null) {
      return _resultCard(
        child: const Text(
          'Tap a date above to see when IRCTC booking opens for it.\n'
          'Booking opens ${IrctcBookingDateScreen.advanceReservationDays} '
          'days before the journey date.',
          style: TextStyle(color: _muted, height: 1.4),
        ),
      );
    }

    final opens = IrctcBookingDateScreen.bookingOpensOn(journey);
    final opensDay = DateUtils.dateOnly(opens);
    final daysLeft = opensDay.difference(today).inDays;
    final journeyPassed = journey.isBefore(today);

    final String note;
    final Color noteColor;
    if (journeyPassed) {
      note = 'This journey date has already passed';
      noteColor = _muted;
    } else if (daysLeft > 0) {
      note = 'Opens in $daysLeft day${daysLeft == 1 ? '' : 's'}';
      noteColor = const Color(0xFFEA580C);
    } else if (daysLeft == 0) {
      note = 'Opens today at 8:00 AM';
      noteColor = const Color(0xFF16A34A);
    } else {
      note = 'Booking is already open';
      noteColor = const Color(0xFF16A34A);
    }

    // Tatkal opens one day before the journey (AC 10:00, non-AC 11:00).
    final tatkal = DateTime(journey.year, journey.month, journey.day - 1);

    return _resultCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Journey on ${DateFormat('EEE, dd MMM yyyy').format(journey)}',
            style: const TextStyle(color: _muted),
          ),
          const SizedBox(height: 12),
          const Text(
            'Booking opens on',
            style: TextStyle(fontSize: 13, color: _muted),
          ),
          const SizedBox(height: 4),
          Text(
            DateFormat('EEEE, dd MMMM yyyy').format(opens),
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: _accent,
            ),
          ),
          const Text(
            'at 8:00 AM',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: _text,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: noteColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              note,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: noteColor,
              ),
            ),
          ),
          const Divider(height: 28, color: Color(0xFFE2E8F0)),
          Text(
            'Tatkal: ${DateFormat('dd MMM yyyy').format(tatkal)} — '
            'AC 10:00 AM, non-AC 11:00 AM',
            style: const TextStyle(fontSize: 13, color: _muted),
          ),
        ],
      ),
    );
  }

  Widget _resultCard({required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: child,
      );
}

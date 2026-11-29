import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';

/// Colours for the IRCTC bookings UI (teal theme, matching the net worth card).
class BookingColors {
  static const primary = Color(0xFF0D9488);
  static const primaryDark = Color(0xFF115E59);
  static const text = Color(0xFF1E293B);
  static const muted = Color(0xFF64748B);
  static const border = Color(0xFFE2E8F0);
  static const background = Color(0xFFF5F5F8);
}

String formatBookingDate(DateTime? d) =>
    d == null ? '-' : DateFormat('dd MMM yyyy').format(d);

String formatBookingTime(DateTime? d) =>
    d == null ? '-' : DateFormat('HH:mm').format(d);

/// Green for confirmed, amber for RAC, orange for waitlist, red for cancelled.
({Color fg, Color bg}) bookingStatusColors(PnrPassenger? p) {
  if (p == null) {
    return (fg: BookingColors.muted, bg: const Color(0xFFF1F5F9));
  }
  if (p.isConfirmed) {
    return (fg: const Color(0xFF16A34A), bg: const Color(0xFFDCFCE7));
  }
  if (p.isCancelled) {
    return (fg: const Color(0xFFDC2626), bg: const Color(0xFFFEE2E2));
  }
  if (p.isRac) {
    return (fg: const Color(0xFFCA8A04), bg: const Color(0xFFFEF9C3));
  }
  return (fg: const Color(0xFFEA580C), bg: const Color(0xFFFFEDD5));
}

class BookingStatusChip extends StatelessWidget {
  const BookingStatusChip({super.key, required this.passenger});

  final PnrPassenger? passenger;

  @override
  Widget build(BuildContext context) {
    final colors = bookingStatusColors(passenger);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        passenger?.statusLabel ?? 'No passengers',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: colors.fg,
        ),
      ),
    );
  }
}

/// "FROM  ──▶  TO" with the time under each station.
class BookingRoute extends StatelessWidget {
  const BookingRoute({
    super.key,
    required this.booking,
    this.stationSize = 18,
    this.trailing,
    this.center,
  });

  final IrctcBooking booking;
  final double stationSize;
  final Widget? trailing;

  /// Shown above the arrow, between the two stations.
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    Widget station(String? name, DateTime? time) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name ?? '-',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: stationSize,
                  fontWeight: FontWeight.w700,
                  color: BookingColors.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                formatBookingTime(time),
                style: const TextStyle(
                  fontSize: 13,
                  color: BookingColors.muted,
                ),
              ),
            ],
          ),
        );

    final arrow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(left: center != null ? 0 : 8, right: 8),
          child: Container(
            width: 48,
            height: 4,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              gradient: LinearGradient(
                colors: [
                  BookingColors.primary.withValues(alpha: 0.1),
                  BookingColors.primary.withValues(alpha: 0.6),
                ],
              ),
            ),
          ),
        ),
        const Icon(Icons.arrow_forward_ios,
            size: 12, color: BookingColors.primary),
      ],
    );

    return Row(
      children: [
        station(booking.departureStation, booking.departureTime),
        if (center != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [center!, const SizedBox(height: 4), arrow],
            ),
          )
        else ...[
          arrow,
          const SizedBox(width: 12),
        ],
        station(booking.arrivalStation, booking.arrivalTime),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// "Chart prepared" / "Chart not prepared" with an icon.
class ChartStatusLabel extends StatelessWidget {
  const ChartStatusLabel({super.key, required this.chartPrepared});

  final bool chartPrepared;

  @override
  Widget build(BuildContext context) {
    final color = chartPrepared ? const Color(0xFF16A34A) : BookingColors.muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          chartPrepared ? Icons.fact_check_outlined : Icons.pending_outlined,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 4),
        Text(
          chartPrepared ? 'Chart prepared' : 'Chart not prepared',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }
}

/// Bold seat / status between the stations:
/// confirmed -> "S8 40"; others -> "WL 12", "RAC 4", "PQWL 7", "CAN".
class BookingSeatStatus extends StatelessWidget {
  const BookingSeatStatus({super.key, required this.passenger});

  final PnrPassenger? passenger;

  @override
  Widget build(BuildContext context) {
    final p = passenger;
    final style = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w800,
      color: bookingStatusColors(p).fg,
    );
    if (p == null) return Text('-', style: style);

    final seat = p.seatNumber?.trim() ?? '';
    final String label;
    if (p.isConfirmed) {
      // "S8 58 MB": the short code keeps this compact label short.
      final place = [p.coach?.trim() ?? '', seat, p.berthType?.trim() ?? '']
          .where((s) => s.isNotEmpty)
          .join(' ');
      // Before a berth is allotted the API may give just "CNF".
      label = place.isEmpty ? 'CNF' : place;
    } else if (p.isCancelled) {
      label = 'CAN';
    } else {
      // SEAT_NUMBER may hold "12" or already "WL12".
      final number = seat.replaceFirst(RegExp(r'^[A-Za-z]+\s*'), '');
      label = number.isEmpty ? p.statusUpper : '${p.statusUpper} $number';
    }
    return Text(label, style: style);
  }
}

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../widgets/booking_widgets.dart';
import 'my_bookings_screen.dart';

/// Wallet's Tickets section: one card per ticket type (Bus, Train, Flight).
/// Train Tickets holds the IRCTC bookings: the card shows the number of
/// upcoming journeys and the next one, and opens [MyBookingsScreen].
class TicketsScreen extends StatefulWidget {
  const TicketsScreen({super.key});

  @override
  State<TicketsScreen> createState() => _TicketsScreenState();
}

class _TicketsScreenState extends State<TicketsScreen> {
  bool _trainLoading = true;
  String? _trainError;
  List<IrctcBooking> _upcomingTrain = [];

  @override
  void initState() {
    super.initState();
    _loadTrain();
  }

  Future<void> _loadTrain() async {
    try {
      final all = await DirectSqlService.getIrctcBookings();
      final now = DateTime.now();
      final far = DateTime(9999);
      final upcoming = all.where((b) => b.isUpcoming(now)).toList()
        ..sort((a, b) => (a.startsAt ?? far).compareTo(b.startsAt ?? far));
      if (!mounted) return;
      setState(() {
        _upcomingTrain = upcoming;
        _trainError = null;
        _trainLoading = false;
      });
    } catch (e) {
      debugPrint('[TicketsScreen] getIrctcBookings failed: $e');
      if (!mounted) return;
      setState(() {
        _trainError = 'Could not load tickets';
        _trainLoading = false;
      });
    }
  }

  Future<void> _openTrainTickets() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const MyBookingsScreen()),
    );
    _loadTrain();
  }

  void _comingSoon(String type) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$type are coming soon')));
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _loadTrain,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          const Text('Tickets',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B))),
          const SizedBox(height: 14),
          _TicketTypeCard(
            icon: Icons.directions_bus_outlined,
            title: 'Bus Tickets',
            count: null,
            onTap: () => _comingSoon('Bus tickets'),
            child: const _Muted('No bus tickets yet'),
          ),
          const SizedBox(height: 12),
          _TicketTypeCard(
            icon: Icons.train_outlined,
            title: 'Train Tickets',
            count: _trainLoading ? null : _upcomingTrain.length,
            onTap: _openTrainTickets,
            child: _buildTrainSummary(),
          ),
          const SizedBox(height: 12),
          _TicketTypeCard(
            icon: Icons.flight_outlined,
            title: 'Flight Tickets',
            count: null,
            onTap: () => _comingSoon('Flight tickets'),
            child: const _Muted('No flight tickets yet'),
          ),
        ],
      ),
    );
  }

  /// Next upcoming IRCTC journey (moved here from the net worth screen).
  Widget _buildTrainSummary() {
    if (_trainLoading) {
      return const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_trainError != null) return _Muted(_trainError!);
    if (_upcomingTrain.isEmpty) return const _Muted('No upcoming journeys');

    final next = _upcomingTrain.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          next.trainTitle.isEmpty ? 'PNR ${next.pnr}' : next.trainTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: BookingColors.text,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          formatBookingDate(next.startsAt),
          style: const TextStyle(fontSize: 12, color: BookingColors.muted),
        ),
        const SizedBox(height: 10),
        BookingRoute(
          booking: next,
          stationSize: 15,
          center: BookingSeatStatus(passenger: next.headlinePassenger),
        ),
        const SizedBox(height: 10),
        ChartStatusLabel(chartPrepared: next.chartPrepared),
      ],
    );
  }
}

/// Rectangle card: left = type icon, upcoming count and label,
/// right = [child] (summary of the next ticket).
class _TicketTypeCard extends StatelessWidget {
  const _TicketTypeCard({
    required this.icon,
    required this.title,
    required this.count,
    required this.onTap,
    required this.child,
  });

  final IconData icon;
  final String title;

  /// Upcoming tickets; null shows '-'.
  final int? count;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: BookingColors.border),
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 92,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, color: BookingColors.primary, size: 26),
                      const SizedBox(height: 6),
                      Text(
                        count == null ? '-' : '$count',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: BookingColors.primaryDark,
                        ),
                      ),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: BookingColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const VerticalDivider(
                  width: 24,
                  thickness: 1,
                  color: BookingColors.border,
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
        child: Text(text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: BookingColors.muted)),
      );
}

import 'package:flutter/material.dart';
import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../services/irctc_booking_notification.dart';
import '../services/pnr_status_service.dart';
import '../widgets/booking_widgets.dart';
import 'add_booking_screen.dart';

/// Train Tickets (IRCTC bookings), opened from the wallet's Tickets
/// section: Upcoming (nearest journey pinned on top, the rest
/// scrollable) and Old (past journeys and cancelled tickets).
class MyBookingsScreen extends StatefulWidget {
  const MyBookingsScreen({super.key});

  @override
  State<MyBookingsScreen> createState() => _MyBookingsScreenState();
}

class _MyBookingsScreenState extends State<MyBookingsScreen> {
  bool _loading = true;
  String? _error;
  List<IrctcBooking> _upcoming = [];
  List<IrctcBooking> _old = [];

  /// PNRs whose live status is being fetched.
  final Set<String> _refreshing = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await DirectSqlService.getIrctcBookings();
      final now = DateTime.now();
      final far = DateTime(9999);
      final upcoming = all.where((b) => b.isUpcoming(now)).toList()
        ..sort((a, b) => (a.startsAt ?? far).compareTo(b.startsAt ?? far));
      final old = all.where((b) => !b.isUpcoming(now)).toList()
        ..sort((a, b) =>
            (b.startsAt ?? DateTime(0)).compareTo(a.startsAt ?? DateTime(0)));
      if (!mounted) return;
      setState(() {
        _upcoming = upcoming;
        _old = old;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load bookings: $e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: BookingColors.background,
        appBar: AppBar(
          title: const Text(
            'Train Tickets',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
          bottom: TabBar(
            labelColor: BookingColors.primary,
            unselectedLabelColor: BookingColors.muted,
            indicatorColor: BookingColors.primary,
            indicatorSize: TabBarIndicatorSize.tab,
            labelStyle:
                const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            tabs: [
              Tab(text: 'Upcoming (${_upcoming.length})'),
              const Tab(text: 'Old'),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _openForm(),
          backgroundColor: BookingColors.primary,
          foregroundColor: Colors.white,
          icon: const Icon(Icons.add),
          label: const Text('Add Booking'),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? _message(_error!)
                : TabBarView(
                    children: [_buildUpcoming(), _buildOld()],
                  ),
      ),
    );
  }

  Widget _message(String text) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(40),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: BookingColors.muted),
              ),
            ),
          ],
        ),
      );

  Widget _buildUpcoming() {
    if (_upcoming.isEmpty) return _message('No upcoming journeys');
    final rest = _upcoming.skip(1).toList();
    return Column(
      children: [
        // Nearest journey stays pinned; only the list below scrolls.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: _FeaturedBookingCard(
            booking: _upcoming.first,
            onView: () => _showDetails(_upcoming.first),
            onRefresh: () => _refreshBooking(_upcoming.first),
            refreshing: _refreshing.contains(_upcoming.first.pnr),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: rest.length,
              itemBuilder: (context, i) => _CompactBookingCard(
                booking: rest[i],
                onView: () => _showDetails(rest[i]),
                onRefresh: () => _refreshBooking(rest[i]),
                refreshing: _refreshing.contains(rest[i].pnr),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOld() {
    if (_old.isEmpty) return _message('No past or cancelled journeys');
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        itemCount: _old.length,
        itemBuilder: (context, i) => _CompactBookingCard(
          booking: _old[i],
          onView: () => _showDetails(_old[i]),
          onRefresh: () => _refreshBooking(_old[i]),
          refreshing: _refreshing.contains(_old[i].pnr),
          showDate: true,
        ),
      ),
    );
  }

  /// Fetches the live PNR status and saves it, keeping passenger names,
  /// purpose and expense link.
  Future<void> _refreshBooking(IrctcBooking booking) async {
    if (_refreshing.contains(booking.pnr)) return;
    setState(() => _refreshing.add(booking.pnr));
    final messenger = ScaffoldMessenger.of(context);
    try {
      final fetched = await PnrStatusService.fetch(booking.pnr);
      final merged = PnrStatusService.mergeWithExisting(fetched, booking);
      await DirectSqlService.saveIrctcBooking(merged, originalPnr: booking.pnr);
      await _load();
      messenger.showSnackBar(SnackBar(
        content: Text(
            'PNR ${booking.pnr}: ${merged.headlinePassenger?.statusLabel ?? 'updated'}'),
        backgroundColor: const Color(0xFF16A34A),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Could not refresh PNR ${booking.pnr}: $e'),
        backgroundColor: Colors.red,
      ));
    } finally {
      if (mounted) setState(() => _refreshing.remove(booking.pnr));
    }
  }

  Future<void> _openForm([IrctcBooking? booking]) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => AddBookingScreen(booking: booking)),
    );
    if (saved == true) _load();
  }

  void _showDetails(IrctcBooking booking) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      builder: (sheetContext) => _BookingDetailsSheet(
        booking: booking,
        onEdit: () {
          Navigator.pop(sheetContext);
          _openForm(booking);
        },
      ),
    );
  }
}

BoxDecoration _cardDecoration() => BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: BookingColors.border),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.03),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
      ],
    );

Widget _refreshButton(VoidCallback onTap, bool refreshing) => SizedBox(
      width: 32,
      height: 28,
      child: refreshing
          ? const Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: BookingColors.primary),
              ),
            )
          : IconButton(
              tooltip: 'Refresh PNR status',
              padding: EdgeInsets.zero,
              iconSize: 20,
              icon: const Icon(Icons.refresh, color: BookingColors.primary),
              onPressed: onTap,
            ),
    );

Widget _titleRow(IrctcBooking booking, {double size = 17, Widget? action}) =>
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            booking.trainTitle.isEmpty
                ? 'PNR ${booking.pnr}'
                : booking.trainTitle,
            style: TextStyle(
              fontSize: size,
              fontWeight: FontWeight.w700,
              color: BookingColors.text,
            ),
          ),
        ),
        const SizedBox(width: 8),
        BookingStatusChip(passenger: booking.headlinePassenger),
        if (action != null) ...[const SizedBox(width: 4), action],
      ],
    );

/// A booking card that opens its details when tapped anywhere. Buttons
/// inside (e.g. refresh) still handle their own taps.
Widget _tappableCard({
  required VoidCallback onTap,
  required BoxDecoration decoration,
  required Widget child,
  EdgeInsetsGeometry? margin,
}) =>
    Container(
      margin: margin,
      decoration: decoration,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    );

Widget _labelValue(String label, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(fontSize: 12, color: BookingColors.muted)),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: BookingColors.text,
          ),
        ),
      ],
    );

class _FeaturedBookingCard extends StatelessWidget {
  const _FeaturedBookingCard({
    required this.booking,
    required this.onView,
    required this.onRefresh,
    required this.refreshing,
  });

  final IrctcBooking booking;
  final VoidCallback onView;
  final VoidCallback onRefresh;
  final bool refreshing;

  /// Your own passenger (by name), else the first one.
  PnrPassenger? get _you {
    final ps = booking.passengers;
    if (ps.isEmpty) return null;
    return ps.firstWhere(
      (p) => p.name.toLowerCase().contains(IrctcBookingNotification.ownerName),
      orElse: () => ps.first,
    );
  }

  @override
  Widget build(BuildContext context) {
    final you = _you;
    // Berth number when confirmed; otherwise the WL / RAC position.
    final seat = you == null
        ? '-'
        : you.isConfirmed
            ? (you.seatNumber ?? '-')
            : you.statusLabel.replaceFirst('Waiting List ', '');

    Widget iconStat(IconData icon, String label, String value) => Expanded(
          child: Row(
            children: [
              Icon(icon, size: 22, color: BookingColors.muted),
              const SizedBox(width: 10),
              _labelValue(label, value),
            ],
          ),
        );

    return _tappableCard(
      onTap: onView,
      decoration: _cardDecoration().copyWith(
        border: Border.all(color: BookingColors.primary.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _titleRow(booking,
              size: 18, action: _refreshButton(onRefresh, refreshing)),
          const SizedBox(height: 14),
          BookingRoute(booking: booking, stationSize: 20),
          const Divider(height: 28, color: BookingColors.border),
          Row(
            children: [
              iconStat(Icons.calendar_today_outlined, 'Date',
                  formatBookingDate(booking.startsAt)),
              iconStat(Icons.schedule, 'Departure',
                  formatBookingTime(booking.departureTime)),
            ],
          ),
          const SizedBox(height: 10),
          ChartStatusLabel(chartPrepared: booking.chartPrepared),
          const Divider(height: 28, color: BookingColors.border),
          Row(
            children: [
              Expanded(flex: 4, child: _labelValue('PNR', booking.pnr)),
              Expanded(
                flex: 2,
                child: _labelValue('Coach', you?.coach ?? booking.coach ?? '-'),
              ),
              Expanded(flex: 2, child: _labelValue('Seat', seat)),
              Expanded(
                flex: 3,
                child: _labelValue('Type', you?.berthTypeLabel ?? '-'),
              ),
            ],
          ),
          if (booking.passengers.length > 1) ...[
            const SizedBox(height: 6),
            Text(
              '${booking.passengers.length} passengers · tap for all seats',
              style: const TextStyle(fontSize: 12, color: BookingColors.muted),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactBookingCard extends StatelessWidget {
  const _CompactBookingCard({
    required this.booking,
    required this.onView,
    required this.onRefresh,
    required this.refreshing,
    this.showDate = false,
  });

  final IrctcBooking booking;
  final VoidCallback onView;
  final VoidCallback onRefresh;
  final bool refreshing;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    return _tappableCard(
      onTap: onView,
      margin: const EdgeInsets.only(bottom: 12),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _titleRow(booking, action: _refreshButton(onRefresh, refreshing)),
          const SizedBox(height: 12),
          BookingRoute(booking: booking),
          const SizedBox(height: 8),
          Text(
            [
              formatBookingDate(booking.startsAt),
              'PNR ${booking.pnr}',
              if (booking.purpose != null) booking.purpose!,
            ].join(' · '),
            style: const TextStyle(fontSize: 12, color: BookingColors.muted),
          ),
          if (!showDate) ...[
            const SizedBox(height: 6),
            ChartStatusLabel(chartPrepared: booking.chartPrepared),
          ],
        ],
      ),
    );
  }
}

class _BookingDetailsSheet extends StatelessWidget {
  const _BookingDetailsSheet({required this.booking, required this.onEdit});

  final IrctcBooking booking;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 110,
                child: Text(label,
                    style: const TextStyle(color: BookingColors.muted)),
              ),
              Expanded(
                child: Text(
                  value,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: BookingColors.text,
                  ),
                ),
              ),
            ],
          ),
        );

    String dateTime(DateTime? d) =>
        d == null ? '-' : '${formatBookingDate(d)}, ${formatBookingTime(d)}';

    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          _titleRow(booking, size: 18),
          const SizedBox(height: 16),
          BookingRoute(booking: booking, stationSize: 20),
          const Divider(height: 28, color: BookingColors.border),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit'),
              style: TextButton.styleFrom(
                foregroundColor: BookingColors.primary,
              ),
            ),
          ),
          row('PNR', booking.pnr),
          if (booking.purpose != null) row('Purpose', booking.purpose!),
          row('Journey date', formatBookingDate(booking.journeyDate)),
          row('Departure', dateTime(booking.departureTime)),
          row('Arrival', dateTime(booking.arrivalTime)),
          row('Booked on', formatBookingDate(booking.bookingDate)),
          row('Chart', booking.chartPrepared ? 'Prepared' : 'Not prepared'),
          if (booking.expenseTransactionId != null)
            row('Expense txn', '#${booking.expenseTransactionId}'),
          const SizedBox(height: 16),
          Text(
            'Passengers (${booking.passengers.length})',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: BookingColors.text,
            ),
          ),
          const SizedBox(height: 8),
          if (booking.passengers.isEmpty)
            const Text('No passengers recorded',
                style: TextStyle(color: BookingColors.muted)),
          for (final p in booking.passengers)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: BookingColors.background,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: BookingColors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          p.isConfirmed
                              ? 'Coach ${p.coach ?? '-'} · Seat ${p.seatNumber ?? '-'}'
                                  '${p.berthTypeLabel != null ? ' · ${p.berthTypeLabel}' : ''}'
                              : (p.coach != null ? 'Coach ${p.coach}' : '—'),
                          style: const TextStyle(
                              fontSize: 12, color: BookingColors.muted),
                        ),
                      ],
                    ),
                  ),
                  BookingStatusChip(passenger: p),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

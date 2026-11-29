import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../services/pnr_status_service.dart';
import '../widgets/booking_widgets.dart';

/// Add or edit an IRCTC booking. Only the PNR is typed in: train, journey
/// and passenger status come from the live PNR API; the user adds passenger
/// names (the API has none) and optionally a purpose / expense link.
/// Pops `true` when something was saved or deleted.
class AddBookingScreen extends StatefulWidget {
  const AddBookingScreen({
    super.key,
    this.booking,
    this.prefill,
    this.focusPurpose = false,
  });

  /// Booking to edit; null to add a new one.
  final IrctcBooking? booking;

  /// Unsaved booking to fill a new one with (e.g. from a push notification).
  /// Ignored when [booking] is given.
  final IrctcBooking? prefill;

  /// Opens with the Purpose field focused (e.g. from the "booking added"
  /// notification, where purpose is the only thing left to fill in).
  final bool focusPurpose;

  @override
  State<AddBookingScreen> createState() => _AddBookingScreenState();
}

class _AddBookingScreenState extends State<AddBookingScreen> {
  final _formKey = GlobalKey<FormState>();
  final _pnr = TextEditingController();
  final _purpose = TextEditingController();
  final _expenseTxnId = TextEditingController();

  /// Journey + passenger status from the API (or the saved booking).
  IrctcBooking? _details;

  /// One name field per passenger in [_details].
  final List<TextEditingController> _names = [];

  bool _fetching = false;
  bool _saving = false;
  String? _fetchError;

  bool get _isEdit => widget.booking != null;

  @override
  void initState() {
    super.initState();
    final b = widget.booking ?? widget.prefill;
    if (b != null) {
      _pnr.text = b.pnr;
      _purpose.text = b.purpose ?? '';
      _expenseTxnId.text = b.expenseTransactionId ?? '';
      _setDetails(b);
    }
  }

  @override
  void dispose() {
    _pnr.dispose();
    _purpose.dispose();
    _expenseTxnId.dispose();
    for (final c in _names) {
      c.dispose();
    }
    super.dispose();
  }

  /// Shows [details] and keeps any names already typed (by position).
  void _setDetails(IrctcBooking details) {
    final typed = _names.map((c) => c.text).toList();
    final old = List.of(_names);
    // Dispose once the old fields are off screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in old) {
        c.dispose();
      }
    });
    _names
      ..clear()
      ..addAll([
        for (var i = 0; i < details.passengers.length; i++)
          TextEditingController(
            text: i < typed.length && typed[i].trim().isNotEmpty
                ? typed[i]
                : _initialName(details.passengers[i]),
          ),
      ]);
    _details = details;
  }

  /// Placeholder "Passenger N" names from the API start empty.
  String _initialName(PnrPassenger p) =>
      RegExp(r'^Passenger \d+$').hasMatch(p.name) ? '' : p.name;

  Future<void> _fetch() async {
    final pnr = _pnr.text.trim();
    if (pnr.length != 10) {
      setState(() => _fetchError = 'Enter the 10-digit PNR');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _fetching = true;
      _fetchError = null;
    });
    try {
      final fetched = await PnrStatusService.fetch(pnr);
      final merged = PnrStatusService.mergeWithExisting(
          fetched, _details ?? widget.booking);
      if (!mounted) return;
      setState(() => _setDetails(merged));
    } catch (e) {
      if (!mounted) return;
      setState(() => _fetchError = 'Could not fetch PNR details: $e');
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<void> _save() async {
    final details = _details;
    if (details == null) {
      setState(() => _fetchError = 'Fetch the PNR details first');
      return;
    }
    if (!_formKey.currentState!.validate()) return;

    final booking = IrctcBooking(
      pnr: details.pnr,
      purpose: _purpose.text,
      bookingDate: details.bookingDate,
      journeyDate: details.journeyDate,
      expenseTransactionId: _expenseTxnId.text.trim(),
      trainNo: details.trainNo,
      trainName: details.trainName,
      departureStation: details.departureStation,
      departureTime: details.departureTime,
      arrivalStation: details.arrivalStation,
      arrivalTime: details.arrivalTime,
      chartPrepared: details.chartPrepared,
      passengers: [
        for (var i = 0; i < details.passengers.length; i++)
          PnrPassenger(
            id: '',
            name: _names[i].text.trim(),
            status: details.passengers[i].status,
            coach: details.passengers[i].coach,
            seatNumber: details.passengers[i].seatNumber,
            berthType: details.passengers[i].berthType,
          ),
      ],
    );

    setState(() => _saving = true);
    try {
      await DirectSqlService.saveIrctcBooking(
        booking,
        originalPnr: widget.booking?.pnr,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isEdit ? 'Booking updated' : 'Booking added'),
          backgroundColor: const Color(0xFF16A34A),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().contains('Duplicate')
          ? 'PNR ${booking.pnr} is already saved'
          : 'Could not save booking: $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final pnr = widget.booking!.pnr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete booking'),
        content: Text('Delete PNR $pnr and its passengers?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await DirectSqlService.deleteIrctcBooking(pnr);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not delete booking: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  InputDecoration _decoration(String label, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: BookingColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: BookingColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: BookingColors.primary),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final details = _details;
    return Scaffold(
      backgroundColor: BookingColors.background,
      appBar: AppBar(
        title: Text(_isEdit ? 'Edit Booking' : 'Add Booking'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        actions: [
          if (_isEdit)
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              onPressed: _saving ? null : _delete,
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            _section('PNR', [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _pnr,
                      enabled: !_isEdit,
                      decoration:
                          _decoration('PNR number', hint: '10-digit PNR'),
                      keyboardType: TextInputType.number,
                      maxLength: 10,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onSubmitted: (_) => _fetch(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _fetching ? null : _fetch,
                      icon: _fetching
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : Icon(_isEdit ? Icons.refresh : Icons.search,
                              size: 18),
                      label: Text(_isEdit ? 'Refresh' : 'Get details'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: BookingColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_fetchError != null)
                Text(_fetchError!,
                    style: const TextStyle(color: Colors.red, fontSize: 12)),
            ]),
            if (details != null) ...[
              _section('Journey', [_journeySummary(details)]),
              _section(
                'Passengers (${details.passengers.length})',
                [
                  if (details.passengers.isEmpty)
                    const Text('No passengers returned for this PNR',
                        style: TextStyle(color: BookingColors.muted)),
                  for (var i = 0; i < details.passengers.length; i++)
                    _passengerRow(i, details.passengers[i]),
                ],
              ),
              _section('Optional', [
                TextField(
                  controller: _purpose,
                  autofocus: widget.focusPurpose,
                  decoration: _decoration('Purpose',
                      hint: 'Office trip, Diwali home visit…'),
                  textCapitalization: TextCapitalization.sentences,
                ),
                TextField(
                  controller: _expenseTxnId,
                  decoration: _decoration('Expense transaction ID',
                      hint: 'ID of the ticket expense'),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ]),
              SizedBox(
                height: 52,
                child: ElevatedButton(
                  onPressed: _saving || _fetching ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: BookingColors.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : Text(
                          _isEdit ? 'Update Booking' : 'Save Booking',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _journeySummary(IrctcBooking d) {
    String dateTime(DateTime? t) =>
        t == null ? '-' : '${formatBookingDate(t)}, ${formatBookingTime(t)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          d.trainTitle.isEmpty ? 'Train details unavailable' : d.trainTitle,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: BookingColors.text,
          ),
        ),
        const SizedBox(height: 12),
        BookingRoute(booking: d, stationSize: 18),
        const SizedBox(height: 12),
        Text('Departure: ${dateTime(d.departureTime)}',
            style: const TextStyle(color: BookingColors.muted)),
        Text('Arrival: ${dateTime(d.arrivalTime)}',
            style: const TextStyle(color: BookingColors.muted)),
        Text('Booked on: ${formatBookingDate(d.bookingDate)}',
            style: const TextStyle(color: BookingColors.muted)),
        const SizedBox(height: 8),
        ChartStatusLabel(chartPrepared: d.chartPrepared),
      ],
    );
  }

  Widget _passengerRow(int index, PnrPassenger p) {
    final place = p.isConfirmed
        ? [
            if (p.coach != null) p.coach!,
            if (p.seatNumber != null) p.seatNumber!,
            if (p.berthTypeLabel != null) p.berthTypeLabel!,
          ].join(' / ')
        : (p.coach ?? '');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: BookingColors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Passenger ${index + 1}',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: BookingColors.text,
                ),
              ),
              if (place.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(place, style: const TextStyle(color: BookingColors.muted)),
              ],
              const Spacer(),
              BookingStatusChip(passenger: p),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _names[index],
            decoration: _decoration('Name'),
            textCapitalization: TextCapitalization.words,
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Name is required' : null,
          ),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: BookingColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: BookingColors.text,
            ),
          ),
          const SizedBox(height: 12),
          for (final child in children) ...[
            child,
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}

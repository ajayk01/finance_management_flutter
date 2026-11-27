import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/google_calendar_service.dart';
import '../utils/irctc_reminder.dart';
import 'irctc_booking_date_screen.dart';

const _accent = Color(0xFFB82D2D);
const _text = Color(0xFF1E293B);
const _muted = Color(0xFF64748B);
const _border = Color(0xFFE2E8F0);
const _background = Color(0xFFF5F5F8);

/// Upcoming reminders this app has added to Google Calendar.
class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key});

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  bool _loading = true;
  String? _error;
  List<CalendarReminder> _reminders = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final reminders = await GoogleCalendarService.instance.listUpcoming();
      if (!mounted) return;
      setState(() {
        _reminders = reminders;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _openAdd() async {
    final added = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AddReminderScreen()),
    );
    if (added == true) _load();
  }

  Future<bool> _confirmDelete(CalendarReminder r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete reminder?'),
        content: Text('"${r.title}" will be removed from Google Calendar.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: _accent)),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    try {
      await GoogleCalendarService.instance.deleteEvent(r.id);
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete: $e')),
        );
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      appBar: AppBar(
        title: const Text('Reminders'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _accent,
        foregroundColor: Colors.white,
        onPressed: _openAdd,
        icon: const Icon(Icons.add_alarm),
        label: const Text('Add Reminder'),
      ),
      body: RefreshIndicator(
        color: _accent,
        onRefresh: _load,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _accent));
    }
    if (_error != null) {
      return _message(
        icon: Icons.error_outline,
        title: 'Could not load reminders',
        body: _error!,
        action: TextButton(onPressed: _load, child: const Text('Retry')),
      );
    }
    if (_reminders.isEmpty) {
      return _message(
        icon: Icons.notifications_none,
        title: 'No upcoming reminders',
        body: 'Tap "Add Reminder" to create one in Google Calendar.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      itemCount: _reminders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final r = _reminders[i];
        return Dismissible(
          key: ValueKey(r.id),
          direction: DismissDirection.endToStart,
          confirmDismiss: (_) => _confirmDelete(r),
          onDismissed: (_) => setState(
            () => _reminders = [..._reminders]..removeWhere((x) => x.id == r.id),
          ),
          background: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            decoration: BoxDecoration(
              color: _accent,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(Icons.delete_outline, color: Colors.white),
          ),
          child: _ReminderCard(reminder: r),
        );
      },
    );
  }

  /// Scrollable so pull-to-refresh still works on empty/error states.
  Widget _message({
    required IconData icon,
    required String title,
    required String body,
    Widget? action,
  }) {
    return ListView(
      padding: const EdgeInsets.all(32),
      children: [
        const SizedBox(height: 60),
        Icon(icon, size: 48, color: _muted),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: _text,
          ),
        ),
        const SizedBox(height: 6),
        Text(body, textAlign: TextAlign.center, style: const TextStyle(color: _muted)),
        if (action != null) Center(child: action),
      ],
    );
  }
}

class _ReminderCard extends StatelessWidget {
  const _ReminderCard({required this.reminder});

  final CalendarReminder reminder;

  @override
  Widget build(BuildContext context) {
    final r = reminder;
    final isTicket = r.type == ReminderType.irctcTicket;
    final today = DateUtils.dateOnly(DateTime.now());
    final daysLeft = DateUtils.dateOnly(r.start).difference(today).inDays;
    final when = switch (daysLeft) {
      0 => 'Today',
      1 => 'Tomorrow',
      _ => 'In $daysLeft days',
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 52,
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Text(
                  DateFormat('MMM').format(r.start).toUpperCase(),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: _accent,
                  ),
                ),
                Text(
                  DateFormat('dd').format(r.start),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: _accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      isTicket ? Icons.train_outlined : Icons.event_note_outlined,
                      size: 14,
                      color: _muted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      r.type.label,
                      style: const TextStyle(fontSize: 11, color: _muted),
                    ),
                    const Spacer(),
                    Text(
                      when,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFEA580C),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  r.title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: _text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  DateFormat('EEE, dd MMM yyyy · h:mm a').format(r.start),
                  style: const TextStyle(fontSize: 13, color: _muted),
                ),
                if (isTicket) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Notifies ${DateFormat('dd MMM').format(r.start.subtract(const Duration(days: 1)))} at 6:00 PM',
                    style: const TextStyle(fontSize: 12, color: _muted),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Form for adding a reminder of either [ReminderType].
class AddReminderScreen extends StatefulWidget {
  const AddReminderScreen({super.key});

  @override
  State<AddReminderScreen> createState() => _AddReminderScreenState();
}

class _AddReminderScreenState extends State<AddReminderScreen> {
  /// "Notify me" choices for general reminders.
  static const _notifyOptions = <(Duration, String)>[
    (Duration.zero, 'At the time'),
    (Duration(minutes: 10), '10 minutes before'),
    (Duration(minutes: 30), '30 minutes before'),
    (Duration(hours: 1), '1 hour before'),
    (Duration(days: 1), '1 day before'),
  ];

  ReminderType _type = ReminderType.irctcTicket;
  final _titleCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  DateTime? _date;
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  Duration _notifyBefore = const Duration(minutes: 10);
  bool _saving = false;
  bool _tatkal = false;
  bool _tatkalAc = true;

  IrctcTicketKind get _ticketKind => !_tatkal
      ? IrctcTicketKind.normal
      : _tatkalAc
          ? IrctcTicketKind.tatkalAc
          : IrctcTicketKind.tatkalNonAc;

  @override
  void dispose() {
    _titleCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  bool get _isTicket => _type == ReminderType.irctcTicket;

  DateTime? get _generalStart => _date == null
      ? null
      : DateTime(_date!.year, _date!.month, _date!.day, _time.hour, _time.minute);

  /// Why the form can't be saved yet, or null when it can.
  String? get _problem {
    final date = _date;
    if (date == null) return _isTicket ? 'Pick a journey date' : 'Pick a date';
    if (_isTicket) {
      if (!_ticketKind.opensAt(date).isAfter(DateTime.now())) {
        return '${_ticketKind.label} booking for this journey date is already open';
      }
      return null;
    }
    if (_titleCtrl.text.trim().isEmpty) return 'Enter a title';
    if (!_generalStart!.isAfter(DateTime.now())) return 'Pick a time in the future';
    return null;
  }

  Theme _themed(Widget child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme.copyWith(primary: _accent),
        ),
        child: child,
      );

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? today,
      firstDate: today,
      lastDate: DateTime(today.year + 2, 12, 31),
      helpText: _isTicket ? 'Journey date' : 'Reminder date',
      builder: (_, child) => _themed(child!),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      builder: (_, child) => _themed(child!),
    );
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _save() async {
    if (_problem != null) return;
    setState(() => _saving = true);
    try {
      if (_isTicket) {
        await addIrctcTicketReminder(
          _date!,
          kind: _ticketKind,
          note: _noteCtrl.text,
        );
      } else {
        await GoogleCalendarService.instance.addEvent(
          title: _titleCtrl.text.trim(),
          description: _noteCtrl.text.trim(),
          start: _generalStart!,
          duration: const Duration(minutes: 30),
          popupReminders: [_notifyBefore],
          type: ReminderType.general,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reminder added to Google Calendar')),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add reminder: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    return Scaffold(
      backgroundColor: _background,
      appBar: AppBar(
        title: const Text('Add Reminder'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _card([
            _label('Reminder type'),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<ReminderType>(
                style: SegmentedButton.styleFrom(
                  selectedBackgroundColor: _accent.withValues(alpha: 0.12),
                  selectedForegroundColor: _accent,
                ),
                segments: const [
                  ButtonSegment(
                    value: ReminderType.irctcTicket,
                    icon: Icon(Icons.train_outlined),
                    label: Text('IRCTC Train Ticket'),
                  ),
                  ButtonSegment(
                    value: ReminderType.general,
                    icon: Icon(Icons.event_note_outlined),
                    label: Text('General'),
                  ),
                ],
                selected: {_type},
                onSelectionChanged: (s) => setState(() => _type = s.first),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          if (_isTicket) _buildTicketFields() else _buildGeneralFields(),
          const SizedBox(height: 12),
          _card([
            _label('Note (optional)'),
            const SizedBox(height: 8),
            TextField(
              controller: _noteCtrl,
              maxLines: 3,
              decoration: _inputDecoration(
                _isTicket ? 'e.g. Chennai → Bengaluru, Shatabdi' : 'Details',
              ),
            ),
          ]),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: problem == null && !_saving ? _save : null,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.alarm_add),
            label: const Text('Add to Google Calendar'),
          ),
          if (problem != null) ...[
            const SizedBox(height: 8),
            Text(
              problem,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTicketFields() {
    final date = _date;
    final kind = _ticketKind;
    final dateFmt = DateFormat('EEE, dd MMM yyyy');
    return _card([
      _label('Ticket type'),
      const SizedBox(height: 8),
      _segmented<bool>(
        selected: _tatkal,
        onChanged: (v) => setState(() => _tatkal = v),
        segments: const [
          ButtonSegment(value: false, label: Text('Normal')),
          ButtonSegment(value: true, label: Text('Tatkal')),
        ],
      ),
      if (_tatkal) ...[
        const SizedBox(height: 10),
        _segmented<bool>(
          selected: _tatkalAc,
          onChanged: (v) => setState(() => _tatkalAc = v),
          segments: const [
            ButtonSegment(value: true, label: Text('AC · 10 AM')),
            ButtonSegment(value: false, label: Text('Non-AC · 11 AM')),
          ],
        ),
      ],
      const SizedBox(height: 14),
      _label('Journey date'),
      const SizedBox(height: 8),
      _pickerTile(
        icon: Icons.calendar_today_outlined,
        text: date == null ? 'Select journey date' : dateFmt.format(date),
        onTap: _pickDate,
      ),
      if (date != null) ...[
        const SizedBox(height: 14),
        _infoRow(
          Icons.lock_open_outlined,
          '${_tatkal ? 'Tatkal' : 'Booking'} opens',
          '${dateFmt.format(kind.opensAt(date))} · '
              '${DateFormat('h:mm a').format(kind.opensAt(date))}',
        ),
        const SizedBox(height: 8),
        _infoRow(
          Icons.notifications_active_outlined,
          'Notification',
          '${dateFmt.format(kind.notifyAt(date))} · 6:00 PM',
        ),
      ] else ...[
        const SizedBox(height: 10),
        Text(
          _tatkal
              ? 'Tatkal opens the day before the journey. You\'ll be notified '
                  'at 6:00 PM the day before Tatkal opens.'
              : 'You\'ll be notified at 6:00 PM the day before booking opens '
                  '(${IrctcBookingDateScreen.advanceReservationDays} days '
                  'before the journey).',
          style: const TextStyle(fontSize: 12, color: _muted, height: 1.4),
        ),
      ],
    ]);
  }

  Widget _segmented<T>({
    required T selected,
    required ValueChanged<T> onChanged,
    required List<ButtonSegment<T>> segments,
  }) =>
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<T>(
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            selectedBackgroundColor: _accent.withValues(alpha: 0.12),
            selectedForegroundColor: _accent,
          ),
          segments: segments,
          selected: {selected},
          onSelectionChanged: (s) => onChanged(s.first),
        ),
      );

  Widget _buildGeneralFields() {
    return _card([
      _label('Title'),
      const SizedBox(height: 8),
      TextField(
        controller: _titleCtrl,
        textCapitalization: TextCapitalization.sentences,
        decoration: _inputDecoration('e.g. Pay electricity bill'),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(
            child: _pickerTile(
              icon: Icons.calendar_today_outlined,
              text: _date == null
                  ? 'Date'
                  : DateFormat('dd MMM yyyy').format(_date!),
              onTap: _pickDate,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _pickerTile(
              icon: Icons.access_time,
              text: _time.format(context),
              onTap: _pickTime,
            ),
          ),
        ],
      ),
      const SizedBox(height: 14),
      _label('Notify me'),
      const SizedBox(height: 8),
      DropdownButtonFormField<Duration>(
        initialValue: _notifyBefore,
        decoration: _inputDecoration(null),
        items: [
          for (final (value, label) in _notifyOptions)
            DropdownMenuItem(value: value, child: Text(label)),
        ],
        onChanged: (v) => setState(() => _notifyBefore = v ?? _notifyBefore),
      ),
    ]);
  }

  Widget _card(List<Widget> children) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: _text,
        ),
      );

  InputDecoration _inputDecoration(String? hint) => InputDecoration(
        hintText: hint,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _accent),
        ),
      );

  Widget _pickerTile({
    required IconData icon,
    required String text,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _border),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: _accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(text, style: const TextStyle(color: _text)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) => Row(
        children: [
          Icon(icon, size: 18, color: _muted),
          const SizedBox(width: 8),
          Text('$label: ', style: const TextStyle(fontSize: 13, color: _muted)),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _text,
              ),
            ),
          ),
        ],
      );
}

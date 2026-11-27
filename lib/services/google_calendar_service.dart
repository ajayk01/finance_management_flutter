import 'dart:convert';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

/// Kinds of reminder the app creates. [id] is stored on the calendar event.
enum ReminderType {
  irctcTicket('irctc_ticket', 'IRCTC Train Ticket'),
  general('general', 'General');

  const ReminderType(this.id, this.label);
  final String id;
  final String label;

  static ReminderType fromId(String? id) =>
      values.firstWhere((t) => t.id == id, orElse: () => general);
}

/// A reminder created by this app, read back from Google Calendar.
class CalendarReminder {
  const CalendarReminder({
    required this.id,
    required this.title,
    required this.start,
    required this.type,
    this.description,
    this.htmlLink,
  });

  final String id;
  final String title;
  final DateTime start;
  final ReminderType type;
  final String? description;
  final String? htmlLink;
}

/// Minimal Google Calendar client for the app's reminders.
///
/// Events made here carry a private extended property ([_sourceKey]) so the
/// app can list only its own reminders, not everything on the calendar.
class GoogleCalendarService {
  GoogleCalendarService._();

  static final GoogleCalendarService instance = GoogleCalendarService._();

  static const _eventsScope = 'https://www.googleapis.com/auth/calendar.events';
  static const _eventsUrl =
      'https://www.googleapis.com/calendar/v3/calendars/primary/events';
  static const _sourceKey = 'appSource';
  static const _sourceValue = 'mobile_app_reminder';
  static const _typeKey = 'reminderType';

  final GoogleSignIn _googleSignIn = GoogleSignIn(scopes: const [_eventsScope]);

  Future<String> _authorization() async {
    var account = _googleSignIn.currentUser;
    account ??= await _googleSignIn.signInSilently();
    account ??= await _googleSignIn.signIn();
    if (account == null) {
      throw StateError('Google sign-in was cancelled.');
    }

    // An existing session may have been granted without the calendar scope.
    final granted = await _googleSignIn.requestScopes(const [_eventsScope]);
    if (!granted) {
      throw StateError('Google Calendar permission was not granted.');
    }

    final authorization = (await account.authHeaders)['Authorization'];
    if (authorization == null || authorization.trim().isEmpty) {
      throw StateError('Google authorization token not available.');
    }
    return authorization;
  }

  void _check(http.Response res) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Google Calendar error ${res.statusCode}: ${res.body}');
    }
  }

  /// Creates an event on the primary calendar. [start] is wall-clock time in
  /// [timeZone]. Each entry in [popupReminders] fires that long before [start].
  /// Returns the event's web link.
  Future<String?> addEvent({
    required String title,
    required DateTime start,
    required Duration duration,
    String? description,
    List<Duration> popupReminders = const [],
    ReminderType type = ReminderType.general,
    String timeZone = 'Asia/Kolkata',
  }) async {
    final authorization = await _authorization();
    final fmt = DateFormat("yyyy-MM-dd'T'HH:mm:ss");

    final body = {
      'summary': title,
      if (description != null && description.isNotEmpty)
        'description': description,
      'start': {'dateTime': fmt.format(start), 'timeZone': timeZone},
      'end': {'dateTime': fmt.format(start.add(duration)), 'timeZone': timeZone},
      'reminders': {
        'useDefault': false,
        'overrides': [
          for (final r in popupReminders)
            {'method': 'popup', 'minutes': r.inMinutes},
        ],
      },
      'extendedProperties': {
        'private': {_sourceKey: _sourceValue, _typeKey: type.id},
      },
    };

    final res = await http.post(
      Uri.parse(_eventsUrl),
      headers: {
        'Authorization': authorization,
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );
    _check(res);
    return (jsonDecode(res.body) as Map<String, dynamic>)['htmlLink'] as String?;
  }

  /// Upcoming reminders created by this app, soonest first.
  Future<List<CalendarReminder>> listUpcoming({int max = 100}) async {
    final authorization = await _authorization();
    final uri = Uri.parse(_eventsUrl).replace(queryParameters: {
      'privateExtendedProperty': '$_sourceKey=$_sourceValue',
      'timeMin': DateTime.now().toUtc().toIso8601String(),
      'singleEvents': 'true',
      'orderBy': 'startTime',
      'maxResults': '$max',
    });
    final res = await http.get(uri, headers: {'Authorization': authorization});
    _check(res);

    final items = (jsonDecode(res.body) as Map<String, dynamic>)['items']
            as List<dynamic>? ??
        const [];
    return [
      for (final raw in items.cast<Map<String, dynamic>>())
        if (_parseStart(raw) case final start?)
          CalendarReminder(
            id: raw['id'] as String,
            title: (raw['summary'] as String?) ?? '(No title)',
            start: start,
            type: ReminderType.fromId(
              ((raw['extendedProperties'] as Map?)?['private']
                  as Map?)?[_typeKey] as String?,
            ),
            description: raw['description'] as String?,
            htmlLink: raw['htmlLink'] as String?,
          ),
    ];
  }

  static DateTime? _parseStart(Map<String, dynamic> event) {
    final start = event['start'] as Map<String, dynamic>?;
    final value = (start?['dateTime'] ?? start?['date']) as String?;
    return value == null ? null : DateTime.tryParse(value)?.toLocal();
  }

  Future<void> deleteEvent(String eventId) async {
    final authorization = await _authorization();
    final res = await http.delete(
      Uri.parse('$_eventsUrl/${Uri.encodeComponent(eventId)}'),
      headers: {'Authorization': authorization},
    );
    // 410 = already deleted.
    if (res.statusCode != 410) _check(res);
  }
}

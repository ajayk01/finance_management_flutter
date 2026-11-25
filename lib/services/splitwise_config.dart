import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Shared Splitwise settings used by every service that talks to Splitwise.

const String splitwiseApiBase = 'https://secure.splitwise.com/api/v3.0/';

/// Splitwise user id of the app owner.
String get splitwiseCurrentUserId =>
    (dotenv.env['SPLITWISE_CURRENT_USER_ID'] ?? '57391213').trim();

/// Default re-authentication callback when the caller supplies none.
Future<void> missingSplitwiseReauthentication() {
  throw StateError('Splitwise session expired. Please sign in again.');
}

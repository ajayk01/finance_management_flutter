import 'dart:convert';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

/// Shared Splitwise settings used by every service that talks to Splitwise.

const String splitwiseApiBase = 'https://secure.splitwise.com/api/v3.0/';

/// Splitwise user id of the app owner.
String get splitwiseCurrentUserId =>
    (dotenv.env['SPLITWISE_CURRENT_USER_ID'] ?? '57391213').trim();

/// Default re-authentication callback when the caller supplies none.
Future<void> missingSplitwiseReauthentication() {
  throw StateError('Splitwise session expired. Please sign in again.');
}

/// A failed Splitwise API call, carrying Splitwise's own error text.
class SplitwiseApiException implements Exception {
  const SplitwiseApiException(this.endpoint, this.message, {this.statusCode});

  final String endpoint;
  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? 'Splitwise API error ($endpoint): $message'
      : 'Splitwise API error ($endpoint, HTTP $statusCode): $message';
}

/// Decodes a Splitwise response body, throwing [SplitwiseApiException] for a
/// non-2xx status, a body that is not a JSON object, or an error reported
/// inside a 2xx body (Splitwise does this for rejected writes).
Map<String, dynamic> decodeSplitwiseResponse(
  String endpoint,
  http.Response response,
) {
  Object? decoded;
  try {
    decoded = jsonDecode(response.body);
  } catch (_) {
    decoded = null;
  }

  final reported = decoded is Map ? _splitwiseErrorText(decoded) : null;
  final ok = response.statusCode >= 200 && response.statusCode < 300;
  if (!ok) {
    final body = response.body.trim();
    throw SplitwiseApiException(
      endpoint,
      reported ?? (body.isEmpty ? 'No error details returned' : body),
      statusCode: response.statusCode,
    );
  }
  if (decoded is! Map) {
    throw SplitwiseApiException(endpoint, 'Unexpected response format');
  }
  if (reported != null) {
    throw SplitwiseApiException(endpoint, reported);
  }
  if (decoded['success'] == false) {
    throw SplitwiseApiException(endpoint, 'Splitwise reported failure');
  }
  return Map<String, dynamic>.from(decoded);
}

/// A required field of a Splitwise response, or a [SplitwiseApiException]
/// when it is missing or of the wrong type.
T requireSplitwiseField<T>(
  String endpoint,
  Map<String, dynamic> response,
  String field,
) {
  final value = response[field];
  if (value is T) return value;
  throw SplitwiseApiException(endpoint, 'Response has no "$field"');
}

String? _splitwiseErrorText(Map<dynamic, dynamic> body) {
  final parts = <String>[];
  void collect(Object? value) {
    if (value == null) return;
    if (value is Map) {
      value.values.forEach(collect);
    } else if (value is Iterable) {
      value.forEach(collect);
    } else {
      final text = value.toString().trim();
      if (text.isNotEmpty) parts.add(text);
    }
  }

  collect(body['errors']);
  collect(body['error']);
  return parts.isEmpty ? null : parts.join('; ');
}

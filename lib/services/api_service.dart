import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_data_cache.dart';

class ApiService {
  // TODO: Update with your actual base URL
  static const String baseUrl = 'https://firebase-finance.vercel.app/api';

  static final ApiService _instance = ApiService._internal();
  factory ApiService() => _instance;
  ApiService._internal();

  final http.Client _client = http.Client();
  // Lazy getter avoids circular singleton initialization with AppDataCache
  AppDataCache get _cache => AppDataCache();

  String? _sessionCookie;

  // Login runs lazily, on the first API call, instead of at app launch.
  static const _username = 'Ajay';
  static const _password = '1q2w3e4r5t-';
  Future<void>? _sessionFuture;

  /// Logs in once if there is no session yet. Concurrent callers share the
  /// same login; a failed login is retried on the next call.
  Future<void> ensureSession() {
    if (_sessionCookie == null) loadCookie();
    if (_sessionCookie != null) return Future.value();
    return _sessionFuture ??= login(_username, _password).then<void>(
      (_) {},
      onError: (Object error) {
        _sessionFuture = null;
        throw error;
      },
    );
  }

  Map<String, String> get _headers {
    final h = <String, String>{'Content-Type': 'application/json'};
    if (_sessionCookie != null) h['Cookie'] = _sessionCookie!;
    return h;
  }

  Future<void> loadCookie() async {
    _sessionCookie = _cache.getSessionCookie();
  }

  // ─── Auth ────────────────────────────────────────────────

  Future<Map<String, dynamic>> login(String username, String password) async {
    final uri = Uri.parse('$baseUrl/login');
    final response = await _client.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'username': username, 'password': password}),
    );
    debugPrint('[API POST] /login → ${response.statusCode}');
    if (response.statusCode == 200) {
      // Extract session cookie from Set-Cookie header
      final setCookie = response.headers['set-cookie'];
      if (setCookie != null) {
        // Parse the cookie name=value (ignore attributes)
        final cookieValue = setCookie.split(';').first;
        _sessionCookie = cookieValue;
        _cache.saveSessionCookie(cookieValue);
      }
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw ApiException(response.statusCode, response.body);
  }

  Future<Map<String, dynamic>> checkSession() async {
    final uri = Uri.parse('$baseUrl/logout');
    final response = await _client.get(uri, headers: _headers);
    debugPrint('[API GET] /logout (session check) → ${response.statusCode}');
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw ApiException(response.statusCode, response.body);
  }

  // ─── Generic Helpers ───────────────────────────────────────

  Future<Map<String, dynamic>> _get(
      String endpoint, Map<String, String>? params) async 
    {
    final uri = Uri.parse('$baseUrl$endpoint')
        .replace(queryParameters: params);
    debugPrint('[API GET] $uri');
    await ensureSession();
    var response = await _client.get(uri, headers: _headers);
    if (response.statusCode == 401 || response.statusCode == 403) {
      // Session expired: log in again and retry once.
      _sessionCookie = null;
      _sessionFuture = null;
      await ensureSession();
      response = await _client.get(uri, headers: _headers);
    }
    debugPrint('[API GET] $endpoint → ${response.statusCode}');
    if (response.statusCode == 200) 
    {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      debugPrint('[API GET] $endpoint response keys: $data');
      return data;
    }
    debugPrint('[API GET] $endpoint ERROR: ${response.body}');
    throw ApiException(response.statusCode, response.body);
  }

  // ─── Catalyst Data Store ──────────────────────────────────

  /// Adds an account to the server's Catalyst `AccountDetails` table, which
  /// maps bank alerts to [id], the account's `Accounts.ID` in this app.
  /// The endpoint is public, so this neither logs in nor sends the session.
  Future<void> createAccountDetails({
    required int id,
    required String name,
  }) async {
    final response = await _client.post(
      Uri.parse('$baseUrl/account-details'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'id': id, 'name': name}),
    );
    debugPrint('[API POST] /account-details → ${response.statusCode}');
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw ApiException(response.statusCode, response.body);
    }
  }

  // ─── 10. Categories ───────────────────────────────────────

  Future<Map<String, dynamic>> getCategories({String type = 'all'}) =>
      _get('/categories', {'type': type});

  // ─── 22. Monthly Income ───────────────────────────────────

  Future<Map<String, dynamic>> getMonthlyIncome({
    required String month,
    required String year,
  }) =>
      _get('/monthly-income', {'month': month, 'year': year});

  // ─── 31. Yearly Summary ───────────────────────────────────

  Future<Map<String, dynamic>> getYearlySummary(String year) =>
      _get('/yearly-summary', {'year': year});
}

class ApiException implements Exception {
  final int statusCode;
  final String body;
  ApiException(this.statusCode, this.body);

  /// The server's own error text, when it sent one.
  String get message {
    try {
      final error = (jsonDecode(body) as Map)['error'];
      if (error is String && error.isNotEmpty) return error;
    } catch (_) {
      // Not JSON, e.g. a gateway error page.
    }
    return 'Server error ($statusCode)';
  }

  @override
  String toString() => 'ApiException($statusCode): $body';
}

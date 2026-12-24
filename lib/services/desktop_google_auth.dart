import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class GoogleSignInCancelledException implements Exception {
  const GoogleSignInCancelledException();

  @override
  String toString() => 'Google sign-in was cancelled.';
}

/// Google sign-in for desktop: consent happens in the system browser, which
/// then redirects to a temporary server on this computer (RFC 8252 + PKCE).
///
/// Unlike the google_sign_in plugin, this needs no Apple signing team.
class DesktopGoogleAuth {
  DesktopGoogleAuth({Future<bool> Function(Uri url)? openBrowser})
      : _openBrowser = openBrowser ??
            ((url) => launchUrl(url, mode: LaunchMode.externalApplication));

  static final instance = DesktopGoogleAuth();

  static const _scope = 'https://www.googleapis.com/auth/drive.file';
  static const _refreshTokenKey = 'google_drive_refresh_token';
  static final _tokenUri = Uri.parse('https://oauth2.googleapis.com/token');

  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(
      accountName: 'finance_app_google',
      usesDataProtectionKeychain: false,
    ),
  );

  final Future<bool> Function(Uri url) _openBrowser;

  String? _accessToken;
  DateTime? _expiresAt;
  Completer<String>? _pendingCode;

  String get _clientId =>
      (dotenv.env['GOOGLE_DESKTOP_CLIENT_ID'] ?? '').trim();
  String get _clientSecret =>
      (dotenv.env['GOOGLE_DESKTOP_CLIENT_SECRET'] ?? '').trim();

  bool get isConfigured => _clientId.isNotEmpty && _clientSecret.isNotEmpty;

  /// The `Authorization` header value, or null when the user has to sign in
  /// and [interactive] is false.
  Future<String?> authorization({required bool interactive}) async {
    if (!isConfigured) {
      throw StateError(
        'Google sign-in is not set up. Add GOOGLE_DESKTOP_CLIENT_ID and '
        'GOOGLE_DESKTOP_CLIENT_SECRET to .env and rebuild the app.',
      );
    }
    final expiresAt = _expiresAt;
    final valid = expiresAt != null && DateTime.now().isBefore(expiresAt);
    if (!valid && !await _refresh()) {
      if (!interactive) return null;
      await _signIn();
    }
    return 'Bearer $_accessToken';
  }

  /// Stops waiting for the browser.
  void cancelSignIn() {
    final pending = _pendingCode;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(const GoogleSignInCancelledException());
    }
  }

  Future<void> signOut() async {
    _accessToken = null;
    _expiresAt = null;
    await _storage.delete(key: _refreshTokenKey);
  }

  Future<bool> _refresh() async {
    final refreshToken = await _storage.read(key: _refreshTokenKey);
    if (refreshToken == null) return false;
    final response = await http.post(_tokenUri, body: {
      'client_id': _clientId,
      'client_secret': _clientSecret,
      'refresh_token': refreshToken,
      'grant_type': 'refresh_token',
    }).timeout(const Duration(seconds: 30));
    // Access was revoked or has expired: the user has to sign in again.
    if (response.statusCode == 400 &&
        response.body.contains('invalid_grant')) {
      await signOut();
      return false;
    }
    await _saveTokens(response);
    return true;
  }

  Future<void> _signIn() async {
    cancelSignIn();
    final verifier = _randomToken();
    final state = _randomToken();
    final code = _pendingCode = Completer<String>();
    // Avoids an unhandled error if cancelled before it is awaited.
    code.future.ignore();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirectUri = 'http://127.0.0.1:${server.port}';
      server.listen((request) => _handleRedirect(request, state, code));

      final opened = await _openBrowser(
        Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
          'client_id': _clientId,
          'redirect_uri': redirectUri,
          'response_type': 'code',
          'scope': _scope,
          'state': state,
          'code_challenge': _base64Url(
            sha256.convert(ascii.encode(verifier)).bytes,
          ),
          'code_challenge_method': 'S256',
          // Both are needed to always receive a refresh token.
          'access_type': 'offline',
          'prompt': 'consent select_account',
        }),
      );
      if (!opened) throw StateError('Could not open the browser.');

      final authCode = await code.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () => throw StateError('Google sign-in timed out.'),
      );
      await _saveTokens(await http.post(_tokenUri, body: {
        'client_id': _clientId,
        'client_secret': _clientSecret,
        'code': authCode,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirectUri,
      }).timeout(const Duration(seconds: 30)));
    } finally {
      if (identical(_pendingCode, code)) _pendingCode = null;
      await server.close();
    }
  }

  Future<void> _handleRedirect(
    HttpRequest request,
    String state,
    Completer<String> code,
  ) async {
    final params = request.uri.queryParameters;
    final response = request.response;
    // Ignore anything that is not the answer to this sign-in.
    if (request.uri.path != '/' || params['state'] != state) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final authCode = params['code'];
    response.headers.contentType = ContentType.html;
    response.write(authCode != null
        ? '<h2>Signed in</h2><p>You can close this tab and return to '
            'Finance App.</p>'
        : '<h2>Sign-in was not completed</h2><p>Return to Finance App to try '
            'again.</p>');
    await response.close();
    if (code.isCompleted) return;
    if (authCode != null) {
      code.complete(authCode);
    } else if (params['error'] == 'access_denied') {
      code.completeError(const GoogleSignInCancelledException());
    } else {
      code.completeError(
        StateError('Google sign-in failed: ${params['error']}'),
      );
    }
  }

  Future<void> _saveTokens(http.Response response) async {
    if (response.statusCode != 200) {
      throw HttpException(
        'Google sign-in failed (${response.statusCode}): ${response.body}',
      );
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final refreshToken = json['refresh_token'] as String?;
    if (refreshToken != null) {
      await _storage.write(key: _refreshTokenKey, value: refreshToken);
    }
    _accessToken = json['access_token'] as String;
    // Renew a minute early so a token never expires mid-request.
    _expiresAt = DateTime.now()
        .add(Duration(seconds: (json['expires_in'] as int) - 60));
  }

  static String _randomToken() {
    final random = Random.secure();
    return _base64Url(List.generate(32, (_) => random.nextInt(256)));
  }

  static String _base64Url(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');
}

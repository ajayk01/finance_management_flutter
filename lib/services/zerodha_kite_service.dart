import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Holdings value and funds read from Kite Connect.
class ZerodhaPortfolioValue {
  const ZerodhaPortfolioValue({
    required this.holdingsInvested,
    required this.holdingsCurrentValue,
    required this.funds,
  });

  /// Sum of qty x average price over equity holdings.
  final double holdingsInvested;

  /// Sum of qty x last price over equity holdings.
  final double holdingsCurrentValue;

  /// Cash in the trading account: `net - available.collateral` for each
  /// enabled segment, so pledged holdings are not counted twice.
  final double funds;

  double get total => holdingsCurrentValue + funds;
}

/// Kite Connect client: in-app login, holdings and funds.
///
/// Reads ZERODHA_API_KEY and ZERODHA_API_SECRET from .env. The access token
/// is kept in secure storage and is reused until Kite expires it (6 AM IST
/// every day); after that the login page opens again.
class ZerodhaKiteService {
  ZerodhaKiteService._();

  static final instance = ZerodhaKiteService._();

  /// The InvestmentAccounts row that holds the Zerodha account.
  static const investmentAccountId = '11';

  static const _baseUrl = 'https://api.kite.trade';
  static const _tokenKey = 'zerodha_access_token';
  static const _tokenTimeKey = 'zerodha_access_token_time';

  // The login keychain works without an Apple signing team.
  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    mOptions: MacOsOptions(
      accountName: 'finance_app_zerodha',
      usesDataProtectionKeychain: false,
    ),
  );

  String get _apiKey => (dotenv.env['ZERODHA_API_KEY'] ?? '').trim();
  String get _apiSecret => (dotenv.env['ZERODHA_API_SECRET'] ?? '').trim();
  String get _userId => (dotenv.env['ZERODHA_USER_ID'] ?? '').trim();
  String get _password => dotenv.env['ZERODHA_PASSWORD'] ?? '';

  void _checkConfig() {
    final missing = [
      if (_apiKey.isEmpty) 'ZERODHA_API_KEY',
      if (_apiSecret.isEmpty) 'ZERODHA_API_SECRET',
    ];
    if (missing.isNotEmpty) {
      throw StateError('Add ${missing.join(' and ')} to the .env file.');
    }
  }

  /// Logs in if needed, then reads holdings and funds.
  Future<ZerodhaPortfolioValue> fetchPortfolioValue(
    BuildContext context,
  ) async {
    _checkConfig();
    var token = await _validToken();
    if (token == null) {
      if (!context.mounted) throw StateError('Zerodha login was cancelled.');
      token = await _login(context);
    }

    try {
      return await _readPortfolio(token);
    } on _KiteTokenException {
      // Token was revoked or expired early: log in once more and retry.
      await _storage.delete(key: _tokenKey);
      if (!context.mounted) throw StateError('Zerodha login was cancelled.');
      token = await _login(context);
      return _readPortfolio(token);
    }
  }

  /// Returns the stored token if it was created after the last 6 AM IST.
  Future<String?> _validToken() async {
    final token = await _storage.read(key: _tokenKey);
    final savedAt = int.tryParse(await _storage.read(key: _tokenTimeKey) ?? '');
    if (token == null || token.isEmpty || savedAt == null) return null;

    final nowIst =
        DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
    var lastExpiryIst = DateTime.utc(nowIst.year, nowIst.month, nowIst.day, 6);
    if (nowIst.isBefore(lastExpiryIst)) {
      lastExpiryIst = lastExpiryIst.subtract(const Duration(days: 1));
    }
    final lastExpiryUtc =
        lastExpiryIst.subtract(const Duration(hours: 5, minutes: 30));
    final savedAtUtc =
        DateTime.fromMillisecondsSinceEpoch(savedAt, isUtc: true);
    return savedAtUtc.isAfter(lastExpiryUtc) ? token : null;
  }

  Future<String> _login(BuildContext context) async {
    final requestToken = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _KiteLoginPage(
          apiKey: _apiKey,
          userId: _userId,
          password: _password,
        ),
      ),
    );
    if (requestToken == null || requestToken.isEmpty) {
      throw StateError('Zerodha login was cancelled.');
    }

    final checksum = sha256
        .convert(utf8.encode(_apiKey + requestToken + _apiSecret))
        .toString();
    final response = await http.post(
      Uri.parse('$_baseUrl/session/token'),
      headers: {'X-Kite-Version': '3'},
      body: {
        'api_key': _apiKey,
        'request_token': requestToken,
        'checksum': checksum,
      },
    );
    final data = _decode(response) as Map<String, dynamic>;
    final accessToken = (data['access_token'] ?? '').toString();
    if (accessToken.isEmpty) {
      throw StateError('Kite did not return an access token.');
    }

    await _storage.write(key: _tokenKey, value: accessToken);
    await _storage.write(
      key: _tokenTimeKey,
      value: DateTime.now().toUtc().millisecondsSinceEpoch.toString(),
    );
    return accessToken;
  }

  Future<ZerodhaPortfolioValue> _readPortfolio(String token) async {
    final results = await Future.wait([
      _get('/portfolio/holdings', token),
      _get('/user/margins', token),
    ]);
    final holdings = results[0] as List<dynamic>;
    final margins = results[1] as Map<String, dynamic>;

    var invested = 0.0;
    var current = 0.0;
    for (final item in holdings) {
      final h = Map<String, dynamic>.from(item as Map);
      final mtf = Map<String, dynamic>.from((h['mtf'] as Map?) ?? const {});
      // Same as the Postman collection: settled + T1 + MTF quantity.
      final settled = _num(h['quantity']) + _num(h['t1_quantity']);
      final mtfQty = _num(mtf['quantity']);
      final qty = settled + mtfQty;
      if (qty <= 0) continue;
      invested += settled * _num(h['average_price']) +
          mtfQty * _num(mtf['average_price']);
      current += qty * _num(h['last_price']);
    }

    var funds = 0.0;
    for (final segment in const ['equity', 'commodity']) {
      final s = margins[segment];
      if (s is! Map || s['enabled'] != true) continue;
      final available =
          Map<String, dynamic>.from((s['available'] as Map?) ?? const {});
      funds += _num(s['net']) - _num(available['collateral']);
    }

    return ZerodhaPortfolioValue(
      holdingsInvested: invested,
      holdingsCurrentValue: current,
      funds: funds,
    );
  }

  Future<dynamic> _get(String path, String token) async {
    final response = await http.get(
      Uri.parse('$_baseUrl$path'),
      headers: {
        'X-Kite-Version': '3',
        'Authorization': 'token $_apiKey:$token',
      },
    );
    return _decode(response);
  }

  dynamic _decode(http.Response response) {
    Map<String, dynamic> body;
    try {
      body = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw StateError('Unexpected Kite response (${response.statusCode}).');
    }
    if (body['status'] == 'success') return body['data'];
    if (body['error_type'] == 'TokenException') throw _KiteTokenException();
    throw StateError(
        '${body['error_type'] ?? 'Kite error'}: ${body['message'] ?? ''}');
  }

  static double _num(Object? v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;
}

class _KiteTokenException implements Exception {}

/// Opens the Kite login page and pops the request_token from the redirect.
///
/// When ZERODHA_USER_ID and ZERODHA_PASSWORD are set, the user ID and
/// password are filled in and submitted once; the 2FA step stays manual.
class _KiteLoginPage extends StatefulWidget {
  const _KiteLoginPage({
    required this.apiKey,
    required this.userId,
    required this.password,
  });

  final String apiKey;
  final String userId;
  final String password;

  @override
  State<_KiteLoginPage> createState() => _KiteLoginPageState();
}

class _KiteLoginPageState extends State<_KiteLoginPage> {
  bool _done = false;
  bool _autofilled = false;

  /// Fills the user ID and password once. Runs only on kite.zerodha.com and
  /// only once, so a wrong password does not loop.
  Future<void> _autofill(InAppWebViewController controller, WebUri? url) async {
    if (_autofilled || _done || url == null) return;
    if (url.host != 'kite.zerodha.com') return;
    if (widget.userId.isEmpty || widget.password.isEmpty) return;
    _autofilled = true;

    // Values are JSON-encoded so quotes in the password can't break the script.
    final userId = jsonEncode(widget.userId);
    final password = jsonEncode(widget.password);
    await controller.evaluateJavascript(source: '''
(function () {
  var tries = 0;
  // The login form is rendered by a framework, so set values through the
  // native setter and fire input events for it to notice them.
  function setValue(el, value) {
    var setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    setter.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  var timer = setInterval(function () {
    tries++;
    var pass = document.querySelector('input[type="password"]');
    var user = document.querySelector('#userid') ||
      document.querySelector('input[type="text"]');
    if (pass && user) {
      clearInterval(timer);
      setValue(user, $userId);
      setValue(pass, $password);
      var button = document.querySelector('button[type="submit"]');
      if (button) setTimeout(function () { button.click(); }, 300);
    } else if (tries > 40) {
      clearInterval(timer);
    }
  }, 250);
})();
''');
  }

  /// True when [url] is the redirect carrying the request token.
  bool _capture(WebUri? url) {
    if (_done || url == null) return false;
    final token = url.queryParameters['request_token'];
    if (token == null || token.isEmpty) return false;
    _done = true;
    if (url.queryParameters['status'] == 'success') {
      Navigator.of(context).pop(token);
    } else {
      Navigator.of(context).pop();
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final loginUrl = 'https://kite.zerodha.com/connect/login?v=3&api_key='
        '${Uri.encodeQueryComponent(widget.apiKey)}';
    return Scaffold(
      appBar: AppBar(title: const Text('Log in to Zerodha')),
      body: InAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(loginUrl)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          useShouldOverrideUrlLoading: true,
        ),
        // The redirect URL may not load, so catch it before navigating.
        shouldOverrideUrlLoading: (controller, action) async =>
            _capture(action.request.url)
                ? NavigationActionPolicy.CANCEL
                : NavigationActionPolicy.ALLOW,
        onLoadStart: (controller, url) => _capture(url),
        onLoadStop: _autofill,
        onUpdateVisitedHistory: (controller, url, _) => _capture(url),
      ),
    );
  }
}

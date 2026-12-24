import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// Copies a backup between the phone and the Mac over the local network.
///
/// The phone shows a one-time code. Both sides derive keys from it, so the
/// code itself is never sent, only its owner can request or replace the
/// phone's data, and the backup is encrypted on the way.
const deviceSyncPort = 8081;

const _challengePath = '/sync/challenge';
const _backupPath = '/sync/backup';
const _restorePath = '/sync/restore';
const _proofHeader = 'x-sync-proof';

class DeviceSyncException implements Exception {
  const DeviceSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _SyncKeys {
  const _SyncKeys(this.encryption, this.proof);

  final List<int> encryption;
  final List<int> proof;

  static Future<_SyncKeys> derive(String code, List<int> salt) =>
      Isolate.run(() async {
        final key = await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 100000,
          bits: 512,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode(normalizeSyncCode(code))),
          nonce: salt,
        );
        final bytes = await key.extractBytes();
        return _SyncKeys(bytes.sublist(0, 32), bytes.sublist(32));
      });

  String proofFor(String challenge) => crypto.Hmac(crypto.sha256, proof)
      .convert(utf8.encode(challenge))
      .toString();
}

String normalizeSyncCode(String code) =>
    code.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

List<int> _randomBytes(int length) {
  final random = Random.secure();
  return List.generate(length, (_) => random.nextInt(256));
}

// Static, so the isolates capture only their arguments.
Future<Uint8List> _seal(String path, List<int> key, String challenge) =>
    Isolate.run(() async {
      final box = await AesGcm.with256bits().encrypt(
        gzip.encode(File(path).readAsBytesSync()),
        secretKey: SecretKey(key),
        aad: utf8.encode(challenge),
      );
      return box.concatenation();
    });

Future<void> _open(
  Uint8List sealed,
  List<int> key,
  String challenge,
  String path,
) =>
    Isolate.run(() async {
      final compressed = await AesGcm.with256bits().decrypt(
        SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16),
        secretKey: SecretKey(key),
        aad: utf8.encode(challenge),
      );
      File(path).writeAsBytesSync(gzip.decode(compressed), flush: true);
    });

/// The phone's side: sends or receives a backup while its screen is open.
class DeviceSyncServer {
  DeviceSyncServer._(
    this._server,
    this.code,
    this._salt,
    this._keys,
    this._createBackup,
    this._restoreBackup,
    this._onStatus,
  );

  static const _maxWrongCodes = 5;
  // No 0/O or 1/I/L, which are easily misread.
  static const _alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

  final HttpServer _server;

  /// Shown on the phone and typed on the Mac.
  final String code;
  final List<int> _salt;
  final _SyncKeys _keys;

  /// Writes a `.sql` backup and returns its path. The file is deleted after.
  final Future<String> Function() _createBackup;

  /// Replaces the phone's data with the `.sql` backup at the given path.
  final Future<void> Function(String path) _restoreBackup;
  final void Function(String status) _onStatus;

  final _challenges = <String>[];
  int _wrongCodes = 0;
  bool _busy = false;

  int get port => _server.port;

  static Future<DeviceSyncServer> start({
    required Future<String> Function() createBackup,
    required Future<void> Function(String path) restoreBackup,
    required void Function(String status) onStatus,
    int port = deviceSyncPort,
  }) async {
    final random = Random.secure();
    final code = List.generate(
      8,
      (_) => _alphabet[random.nextInt(_alphabet.length)],
    ).join();
    final salt = _randomBytes(16);
    final keys = await _SyncKeys.derive(code, salt);
    final server = DeviceSyncServer._(
      await HttpServer.bind(InternetAddress.anyIPv4, port),
      code,
      salt,
      keys,
      createBackup,
      restoreBackup,
      onStatus,
    );
    server._server.listen((request) async {
      try {
        await server._handle(request);
      } catch (_) {
        // The Mac disconnected: it can simply connect again.
        onStatus('The connection was interrupted. Try again on your Mac.');
      }
    });
    return server;
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    if (request.method != (path == _restorePath ? 'POST' : 'GET')) {
      return _reject(request, HttpStatus.methodNotAllowed);
    }
    switch (path) {
      case _challengePath:
        final challenge = base64UrlEncode(_randomBytes(16));
        _challenges.add(challenge);
        if (_challenges.length > 10) _challenges.removeAt(0);
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({
          'salt': base64Encode(_salt),
          'challenge': challenge,
        }));
        await response.close();
      case _backupPath:
        await _authorized(request, () => _sendBackup(request));
      case _restorePath:
        await _authorized(request, () => _receiveBackup(request));
      default:
        await _reject(request, HttpStatus.notFound);
    }
  }

  /// Runs [action] if the Mac proves it knows the code, one at a time.
  Future<void> _authorized(
    HttpRequest request,
    Future<void> Function() action,
  ) async {
    if (_wrongCodes >= _maxWrongCodes) {
      return _reject(request, HttpStatus.tooManyRequests);
    }
    final challenge = _challengeOf(request);
    // Each challenge works once, so a recorded request cannot be replayed.
    final known = _challenges.remove(challenge);
    if (!known ||
        request.headers.value(_proofHeader) != _keys.proofFor(challenge)) {
      _wrongCodes++;
      _onStatus(_wrongCodes >= _maxWrongCodes
          ? 'Too many wrong codes. Stop and start again for a new code.'
          : 'Someone entered a wrong code.');
      return _reject(request, HttpStatus.forbidden);
    }
    if (_busy) return _reject(request, HttpStatus.conflict);
    _busy = true;
    try {
      await action();
    } finally {
      _busy = false;
    }
  }

  static String _challengeOf(HttpRequest request) =>
      request.uri.queryParameters['challenge'] ?? '';

  Future<void> _sendBackup(HttpRequest request) async {
    final response = request.response;
    _onStatus('Sending your data...');
    final Uint8List sealed;
    try {
      final path = await _createBackup();
      try {
        sealed = await _seal(path, _keys.encryption, _challengeOf(request));
      } finally {
        await File(path).delete();
      }
    } catch (error) {
      _onStatus('Could not prepare the data: $error');
      return _reply(response, HttpStatus.internalServerError);
    }
    response.contentLength = sealed.length;
    response.add(sealed);
    await response.close();
    _onStatus('Sent. Continue on your Mac.');
  }

  Future<void> _receiveBackup(HttpRequest request) async {
    final response = request.response;
    _onStatus('Receiving data from your Mac...');
    final sealed = BytesBuilder(copy: false);
    await request.timeout(const Duration(seconds: 30)).forEach(sealed.add);
    final directory = await Directory.systemTemp.createTemp('mac_sync');
    try {
      final path = '${directory.path}/mac.sql';
      await _open(
          sealed.takeBytes(), _keys.encryption, _challengeOf(request), path);
      _onStatus('Importing data from your Mac...');
      await _restoreBackup(path);
    } catch (error) {
      _onStatus('Import failed. The data on this phone was not changed.\n'
          '$error');
      return _reply(response, HttpStatus.internalServerError);
    } finally {
      await directory.delete(recursive: true);
    }
    _onStatus("Done. This phone now has your Mac's data.");
    await _reply(response, HttpStatus.ok);
  }

  /// Reads the rest of the request first: the Mac only sees the answer once
  /// it has finished sending.
  Future<void> _reject(HttpRequest request, int status) async {
    await request.drain<void>();
    await _reply(request.response, status);
  }

  Future<void> _reply(HttpResponse response, int status) {
    response.statusCode = status;
    return response.close();
  }

  /// This device's local network addresses, Wi-Fi first.
  static Future<List<String>> localAddresses() async {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    bool isWifi(NetworkInterface i) =>
        i.name.startsWith('wlan') || i.name == 'en0';
    bool isPrivate(InternetAddress address) {
      final [a, b, _, _] = address.rawAddress;
      return a == 10 ||
          (a == 172 && b >= 16 && b < 32) ||
          (a == 192 && b == 168);
    }

    return [
      for (final wifi in [true, false])
        for (final interface in interfaces)
          if (isWifi(interface) == wifi)
            for (final address in interface.addresses)
              if (isPrivate(address)) address.address,
    ];
  }
}

/// The Mac's side: downloads the phone's data to [target] as a `.sql` backup.
Future<void> downloadFromPhone({
  required String address,
  required String code,
  required File target,
}) =>
    _withPhone(address, code, (client, base, challenge, keys) async {
      final request = await client.getUrl(base.replace(
        path: _backupPath,
        queryParameters: {'challenge': challenge},
      ));
      request.headers.set(_proofHeader, keys.proofFor(challenge));
      final response =
          await request.close().timeout(const Duration(minutes: 3));
      _checkStatus(
        response.statusCode,
        failed: 'Your phone could not prepare its data. See the message there.',
      );
      final sealed = BytesBuilder(copy: false);
      await response.timeout(const Duration(seconds: 30)).forEach(sealed.add);
      await target.parent.create(recursive: true);
      await _open(sealed.takeBytes(), keys.encryption, challenge, target.path);
    });

/// The Mac's side: replaces the phone's data with the `.sql` backup [source].
/// Completes once the phone has imported it.
Future<void> uploadToPhone({
  required String address,
  required String code,
  required File source,
}) =>
    _withPhone(address, code, (client, base, challenge, keys) async {
      final sealed = await _seal(source.path, keys.encryption, challenge);
      final request = await client.postUrl(base.replace(
        path: _restorePath,
        queryParameters: {'challenge': challenge},
      ));
      request.headers.set(_proofHeader, keys.proofFor(challenge));
      request.contentLength = sealed.length;
      request.add(sealed);
      final HttpClientResponse response;
      try {
        response = await request.close().timeout(const Duration(minutes: 5));
      } on Exception {
        // The phone may have received everything before the connection broke.
        throw const DeviceSyncException(
            'The connection was interrupted. Check your phone to see whether '
            'the import finished, then try again if needed.');
      }
      _checkStatus(
        response.statusCode,
        failed: 'Your phone could not import the data. See the message there.',
      );
    });

void _checkStatus(int status, {required String failed}) {
  switch (status) {
    case HttpStatus.ok:
      return;
    case HttpStatus.forbidden:
      throw const DeviceSyncException(
          'Wrong code. Check the code on your phone.');
    case HttpStatus.tooManyRequests:
      throw const DeviceSyncException(
          'Too many wrong codes. Stop and start sync on your phone to get a '
          'new code.');
    case HttpStatus.conflict:
      throw const DeviceSyncException(
          'Your phone is already syncing. Wait a moment and try again.');
    case HttpStatus.notFound || HttpStatus.methodNotAllowed:
      throw const DeviceSyncException(
          'Update Finance App on your phone, then try again.');
    default:
      throw DeviceSyncException(failed);
  }
}

/// Connects to the phone, derives the keys from [code] and runs [action].
Future<void> _withPhone(
  String address,
  String code,
  Future<void> Function(
    HttpClient client,
    Uri base,
    String challenge,
    _SyncKeys keys,
  ) action,
) async {
  final parsed = Uri.tryParse('http://${address.trim()}');
  if (parsed == null || parsed.host.isEmpty) {
    throw const DeviceSyncException(
        'Enter the IP address shown on your phone.');
  }
  final base = Uri(
    scheme: 'http',
    host: parsed.host,
    port: parsed.hasPort ? parsed.port : deviceSyncPort,
  );
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    // The phone is on this network: a proxy could not reach it.
    ..findProxy = (_) => 'DIRECT';
  try {
    final hello =
        await (await client.getUrl(base.replace(path: _challengePath)))
            .close()
            .timeout(const Duration(seconds: 15));
    if (hello.statusCode != HttpStatus.ok) {
      throw const DeviceSyncException(
          'That address is not the Sync with Mac screen of Finance App.');
    }
    final json = jsonDecode(await utf8.decodeStream(hello)) as Map;
    final challenge = json['challenge'] as String;
    final keys =
        await _SyncKeys.derive(code, base64Decode(json['salt'] as String));
    await action(client, base, challenge, keys);
  } on SocketException {
    throw _unreachable;
  } on TimeoutException {
    throw _unreachable;
  } on FormatException {
    throw const DeviceSyncException(
        'That address is not the Sync with Mac screen of Finance App.');
  } on HttpException {
    throw const DeviceSyncException(
        'The connection was interrupted. Try again.');
  } on SecretBoxAuthenticationError {
    throw const DeviceSyncException(
        'The data was damaged on the way. Try again.');
  } finally {
    client.close(force: true);
  }
}

const _unreachable = DeviceSyncException(
  'Could not reach your phone. Check that:\n'
  '• both devices are on the same Wi-Fi\n'
  '• Sync with Mac is started and open on your phone\n'
  '• Finance App is allowed in System Settings > Privacy & Security > '
  'Local Network on this Mac',
);

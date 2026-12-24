import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// The user's passphrase did not match the key that encrypted the card
/// details already in the database.
class WrongCardKeyException implements Exception {
  const WrongCardKeyException();
  @override
  String toString() => 'The encryption key does not match the saved cards';
}

/// Encrypts / decrypts card details with AES-256-GCM.
///
/// The AES key is derived from a passphrase the user types once (PBKDF2),
/// then kept in the phone's secure storage (Android Keystore / iOS Keychain),
/// locked behind the phone's own fingerprint / face / PIN check. Because
/// the key comes from the passphrase, typing the same passphrase on a new
/// phone (or after a reinstall) gives back the same key.
class CardCryptoService {
  CardCryptoService._();
  static final CardCryptoService instance = CardCryptoService._();

  static const _storageKey = 'card_details_aes_key';

  // Fixed salt: the same passphrase must give the same key on every device.
  static final _salt = utf8.encode('finance_app.card_details.v1');
  static const _pbkdf2Iterations = 100000;

  static final _aes = AesGcm.with256bits();

  // Separate namespace + no auto-reset, so this never touches (or wipes)
  // the app's other secure-storage entries.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions.biometric(
      enforceBiometrics: true,
      resetOnError: false,
      storageNamespace: 'card_details_key',
      biometricPromptTitle: 'Unlock card details',
      biometricPromptSubtitle: 'Use fingerprint, face or your phone PIN',
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.passcode,
      accessControlFlags: [AccessControlFlag.userPresence],
    ),
    // The login keychain cannot prompt by itself; getKey does it instead.
    mOptions: MacOsOptions(
      accountName: 'finance_app_card_key',
      usesDataProtectionKeychain: false,
    ),
  );

  /// Kept in memory after the first unlock so the user is asked only once
  /// per app session.
  SecretKey? _key;

  bool get isUnlocked => _key != null;

  static final _localAuth = LocalAuthentication();

  /// Returns the AES key, asking for the phone's lock to read it.
  ///
  /// When the phone has no key yet, [askPassphrase] is called to get one
  /// from the user (return null if they cancel). [sampleCipherText] is an
  /// already-saved encrypted value, used to check the passphrase is the
  /// same one used before; pass null when nothing is saved yet.
  ///
  /// [requireFreshAuth]: ask for the phone's lock even when the key is
  /// already in memory (used before showing decrypted values). Needed
  /// because secure storage itself only prompts on the first read after
  /// the app starts.
  ///
  /// Returns null if the user cancelled. Throws [WrongCardKeyException]
  /// for a wrong passphrase; phone-lock errors are rethrown as they are.
  Future<SecretKey?> getKey({
    required Future<String?> Function() askPassphrase,
    String? sampleCipherText,
    bool requireFreshAuth = false,
  }) async {
    final cached = _key;
    if (cached != null) {
      if (requireFreshAuth && !await _confirmUser()) return null;
      return cached;
    }

    final stored = await _storage.read(key: _storageKey);
    if (stored != null) {
      if (Platform.isMacOS && !await _confirmUser()) return null;
      return _key = SecretKey(base64Decode(stored));
    }

    final passphrase = await askPassphrase();
    if (passphrase == null || passphrase.isEmpty) return null;

    final key = await _deriveKey(passphrase);
    if (sampleCipherText != null) {
      try {
        await decryptWith(key, sampleCipherText);
      } on SecretBoxAuthenticationError {
        throw const WrongCardKeyException();
      }
    }
    await _storage.write(
      key: _storageKey,
      value: base64Encode(await key.extractBytes()),
    );
    return _key = key;
  }

  /// Phone lock prompt (fingerprint / face / PIN). False if cancelled.
  Future<bool> _confirmUser() async {
    try {
      return await _localAuth.authenticate(
        localizedReason: 'Unlock to view card details',
        biometricOnly: false,
      );
    } on LocalAuthException catch (e) {
      if (e.code == LocalAuthExceptionCode.userCanceled ||
          e.code == LocalAuthExceptionCode.systemCanceled) {
        return false;
      }
      rethrow;
    }
  }

  Future<SecretKey> _deriveKey(String passphrase) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: passphrase, nonce: _salt);
  }

  /// Base64 of nonce (12 bytes) + cipher text + GCM tag (16 bytes).
  Future<String> encryptWith(SecretKey key, String plainText) async {
    final box = await _aes.encrypt(utf8.encode(plainText), secretKey: key);
    return base64Encode(box.concatenation());
  }

  /// Like [decryptWith], but returns [value] unchanged when it is not
  /// encrypted at all: rows saved before the network / IFSC / branch were
  /// encrypted still hold those as plain text. (Encrypted values are base64
  /// of at least 29 bytes; "VISA", "HDFC0001234" or a branch name are not.)
  Future<String> decryptOrPlain(SecretKey key, String value) async {
    List<int> bytes;
    try {
      bytes = base64Decode(value);
    } on FormatException {
      return value;
    }
    const overhead = 12 + 16; // nonce + GCM tag
    if (bytes.length <= overhead) return value;
    return decryptWith(key, value);
  }

  /// Throws [SecretBoxAuthenticationError] if [key] is not the one used to
  /// encrypt [cipherText].
  Future<String> decryptWith(SecretKey key, String cipherText) async {
    final box = SecretBox.fromConcatenation(
      base64Decode(cipherText),
      nonceLength: _aes.nonceLength,
      macLength: _aes.macAlgorithm.macLength,
    );
    return utf8.decode(await _aes.decrypt(box, secretKey: key));
  }
}

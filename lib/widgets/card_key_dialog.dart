import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';

/// Gets the encryption key for saving / showing secure details: phone lock
/// (fingerprint / face / PIN), or the encryption key dialog if this phone
/// does not have the key yet. Returns null if the user cancelled.
///
/// [sampleCipherText] checks a typed key; when null, any saved encrypted
/// value is looked up (none saved = first time, key typed twice).
Future<SecretKey?> unlockEncryptionKey(
  BuildContext context, {
  String? sampleCipherText,
  bool requireFreshAuth = false,
}) async {
  final crypto = CardCryptoService.instance;
  var sample = sampleCipherText;
  if (sample == null && !crypto.isUnlocked) {
    sample = await DirectSqlService.getSampleEncryptedValue();
  }
  return crypto.getKey(
    askPassphrase: () async => context.mounted
        ? askCardEncryptionKey(context, firstTime: sample == null)
        : null,
    sampleCipherText: sample,
    requireFreshAuth: requireFreshAuth,
  );
}

/// User-facing message for an [unlockEncryptionKey] error, or null if [e]
/// is not an unlock error.
String? unlockErrorMessage(Object e) {
  if (e is WrongCardKeyException) {
    return 'Wrong encryption key. Use the same key you used before.';
  }
  if (e is LocalAuthException) {
    return e.code == LocalAuthExceptionCode.noCredentialsSet
        ? 'Set a screen lock on your phone first'
        : 'Could not unlock: ${e.code.name}';
  }
  if (e is PlatformException) return 'Could not unlock: ${e.message ?? e.code}';
  return null;
}

/// Asks the user for the card-details encryption key (passphrase).
/// [firstTime] = no card saved yet, so the key is typed twice to avoid a
/// typo locking the data. Returns null if cancelled.
Future<String?> askCardEncryptionKey(
  BuildContext context, {
  required bool firstTime,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PassphraseDialog(firstTime: firstTime),
  );
}

/// Dialog that asks for the encryption key (passphrase).
class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.firstTime});
  final bool firstTime;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _formKey = GlobalKey<FormState>();
  final _key = TextEditingController();
  final _confirm = TextEditingController();
  bool _show = false;

  @override
  void dispose() {
    _key.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _done() {
    if (_formKey.currentState!.validate()) Navigator.pop(context, _key.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.firstTime
          ? 'Create encryption key'
          : 'Enter your encryption key'),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.firstTime
                    ? 'This key encrypts your card details. Remember it: you '
                        'will need it on a new phone or after reinstalling the '
                        'app. Without it the saved cards cannot be read.'
                    : 'This phone does not have your encryption key yet. Enter '
                        'the same key you used before.',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _key,
                obscureText: !_show,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Encryption key',
                  suffixIcon: IconButton(
                    icon: Icon(_show
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                ),
                validator: (v) => (v ?? '').length < 8
                    ? 'Use at least 8 characters'
                    : null,
                onFieldSubmitted: widget.firstTime ? null : (_) => _done(),
              ),
              if (widget.firstTime) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirm,
                  obscureText: !_show,
                  decoration:
                      const InputDecoration(labelText: 'Confirm encryption key'),
                  validator: (v) =>
                      v != _key.text ? 'Keys do not match' : null,
                  onFieldSubmitted: (_) => _done(),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(onPressed: _done, child: const Text('Continue')),
      ],
    );
  }
}

/// Shared parsing for loosely typed values (MySQL rows, JSON, form input).
/// Use these instead of per-file `_toDouble` / `_toInt` helpers.
library;

/// num -> double; String/other -> parsed text; null or unparsable -> 0.
double parseDouble(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString()) ?? 0;
}

/// int/num -> int; other -> parsed text; null or unparsable -> null.
int? parseInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString());
}

/// Parses a database id that must be a positive integer; throws
/// `ArgumentError('Invalid <name>: <value>')` otherwise.
int requirePositiveId(String value, {required String name}) {
  final id = int.tryParse(value);
  if (id == null || id <= 0) {
    throw ArgumentError('Invalid $name: $value');
  }
  return id;
}

/// Blank or null text -> null; otherwise the parsed int (null if invalid).
int? parseOptionalInt(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  return int.tryParse(value);
}

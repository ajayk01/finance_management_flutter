import 'package:intl/intl.dart';

final NumberFormat inrFormat = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
final NumberFormat inrFormatNoDecimal = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);

String formatINR(double amount, {int decimals = 2}) {
  if (decimals == 0) return inrFormatNoDecimal.format(amount);
  return inrFormat.format(amount);
}

/// Plain number text for input fields: whole numbers without decimals
/// ("1849"), others with 2 decimals ("12.50"), or as-is when
/// [fullPrecision] is true ("12.345").
String formatPlainNumber(double value, {bool fullPrecision = false}) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return fullPrecision ? value.toString() : value.toStringAsFixed(2);
}

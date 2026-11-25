/// Charges (platform fees etc.) are stored as their own expense row whose
/// NOTES is "Charges for <base transaction id>". This file is the single
/// definition of that convention; use it for writing, reading and SQL.
library;

const String chargesNotePrefix = 'Charges for ';

/// NOTES text for the charges row of base transaction [baseTransactionId].
String chargesNote(Object baseTransactionId) =>
    '$chargesNotePrefix$baseTransactionId';

final RegExp _chargesNotePattern = RegExp(r'^Charges for (\d+)$');

/// The base transaction id a charges note points to, or null if [note] is
/// not a charges note.
String? baseIdFromChargesNote(String? note) =>
    _chargesNotePattern.firstMatch(note?.trim() ?? '')?.group(1);

/// SQL expression: total charges linked to the transaction aliased
/// [transactionAlias] (e.g. `t`).
String linkedChargesSql(String transactionAlias) =>
    '(SELECT COALESCE(SUM(ch.AMOUNT), 0) FROM Transactions ch '
    "WHERE ch.NOTES = CONCAT('$chargesNotePrefix', $transactionAlias.ID))";

/// SQL condition: the row aliased [transactionAlias] is not a charges row
/// by its note.
String notChargesNoteSql(String transactionAlias) =>
    '($transactionAlias.NOTES IS NULL OR '
    "$transactionAlias.NOTES NOT LIKE '$chargesNotePrefix%')";

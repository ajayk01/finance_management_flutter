import 'package:flutter/material.dart';

import '../services/card_crypto_service.dart';
import '../services/direct_sql_service.dart';
import '../widgets/card_key_dialog.dart';
import '../widgets/document_card.dart';
import '../widgets/secure_form_page.dart';

/// Wallet -> Documents -> Add document. Pops with true once saved.
class AddDocumentScreen extends StatelessWidget {
  const AddDocumentScreen({super.key});

  @override
  Widget build(BuildContext context) => const SecureFormPage(
        title: 'Add Document',
        child: _AddDocumentForm(),
      );
}

/// One name / value pair of a card-type document: the side of the card it
/// is on ([back]), and where its name and value sit on that side (fractions
/// of the card's width and height) and how big each is drawn. [index] is
/// its place among the details of its side.
class _FieldRow {
  _FieldRow(int index, {required this.back}) {
    final (name, value) = defaultCardPositions(index);
    namePosition = name;
    valuePosition = value;
  }

  final bool back;
  final name = TextEditingController();
  final value = TextEditingController();
  late Offset namePosition;
  late Offset valuePosition;
  double nameSize = defaultNameSize;
  double valueSize = defaultValueSize;

  void dispose() {
    name.dispose();
    value.dispose();
  }
}

/// Form to save a document: a card (free name / value fields, laid out by
/// the user on the front and back of a resizable card) or a paper (one
/// link). The document name
/// and every field name and value are encrypted on the phone before they
/// are sent to the database (see [CardCryptoService]); the card's size and
/// the positions on it are saved as plain numbers.
class _AddDocumentForm extends StatefulWidget {
  const _AddDocumentForm();

  @override
  State<_AddDocumentForm> createState() => _AddDocumentFormState();
}

class _AddDocumentFormState extends State<_AddDocumentForm> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _linkController = TextEditingController();
  final List<_FieldRow> _fields = [_FieldRow(0, back: false)];

  int _cardColor = defaultCardColor;

  /// Side of the card shown in the preview.
  bool _showBack = false;

  /// The text picked on the card for the Text size slider: a detail, and
  /// its name (true) or its value (false).
  _FieldRow? _selected;
  bool _selectedIsName = false;

  int _type = DocumentType.card;
  double _cardWidth = defaultCardWidth;
  double _cardHeight = defaultCardHeight;
  bool _submitting = false;

  bool get _isPaper => _type == DocumentType.paper;

  @override
  void dispose() {
    _nameController.dispose();
    _linkController.dispose();
    for (final f in _fields) {
      f.dispose();
    }
    super.dispose();
  }

  void _removeField(_FieldRow field) {
    setState(() {
      _fields.remove(field);
      if (_selected == field) _selected = null;
    });
    field.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _submitting = true);
    try {
      final crypto = CardCryptoService.instance;
      final key = await unlockEncryptionKey(context);
      if (key == null) return; // user cancelled

      await DirectSqlService.saveDocument(
        encryptedName:
            await crypto.encryptWith(key, _nameController.text.trim()),
        type: _type,
        cardWidth: _isPaper ? null : _round(_cardWidth, 2),
        cardHeight: _isPaper ? null : _round(_cardHeight, 2),
        cardColor: _isPaper ? null : _cardColor,
        fields: _isPaper
            ? [
                EncryptedDocumentField(
                  name: await crypto.encryptWith(
                      key, DocumentType.paperLinkField),
                  value: await crypto.encryptWith(
                      key, _linkController.text.trim()),
                ),
              ]
            : [
                for (final f in _fields)
                  EncryptedDocumentField(
                    name: await crypto.encryptWith(key, f.name.text.trim()),
                    value: await crypto.encryptWith(key, f.value.text.trim()),
                    side: f.back ? DocumentSide.back : DocumentSide.front,
                    nameX: _round(f.namePosition.dx, 4),
                    nameY: _round(f.namePosition.dy, 4),
                    valueX: _round(f.valuePosition.dx, 4),
                    valueY: _round(f.valuePosition.dy, 4),
                    nameSize: _round(f.nameSize, 2),
                    valueSize: _round(f.valueSize, 2),
                  ),
              ],
      );

      if (!mounted) return;
      _showSnack('Document saved securely', const Color(0xFF22C55E));
      Navigator.pop(context, true);
    } catch (e) {
      _showSnack(unlockErrorMessage(e) ?? 'Failed to save the document: $e',
          const Color(0xFFEF4444));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// [value] to the number of decimals its DECIMAL column keeps.
  static double _round(double value, int decimals) =>
      double.parse(value.toStringAsFixed(decimals));

  List<_FieldRow> _fieldsOn({required bool back}) => [
        for (final f in _fields)
          if (f.back == back) f
      ];

  void _addField({required bool back}) => setState(() {
        _fields.add(_FieldRow(_fieldsOn(back: back).length, back: back));
        // Show the side the new detail landed on.
        _showBack = back;
      });

  /// The live card, one side at a time: redrawn on every keystroke in a
  /// detail row.
  List<Widget> _buildCard() {
    final shown = _fieldsOn(back: _showBack);
    final selected = _selected;
    final selectedIndex = selected == null ? -1 : shown.indexOf(selected);
    return [
      Center(
        child: CardSideToggle(
          back: _showBack,
          onChanged: (back) => setState(() {
            _showBack = back;
            _selected = null;
          }),
        ),
      ),
      const SizedBox(height: 10),
      ListenableBuilder(
        listenable: Listenable.merge([
          for (final f in _fields) ...[f.name, f.value],
        ]),
        builder: (context, _) => DocumentCard(
          width: _cardWidth,
          height: _cardHeight,
          color: _cardColor,
          selected: selectedIndex < 0 ? null : (selectedIndex, _selectedIsName),
          onSelected: _submitting
              ? null
              : (index, isName) => setState(() {
                    _selected = shown[index];
                    _selectedIsName = isName;
                  }),
          fields: [
            for (final f in shown)
              DocumentCardField(
                // Placeholders, so an empty detail can already be placed.
                name: f.name.text.trim().isEmpty ? 'Name' : f.name.text.trim(),
                value:
                    f.value.text.trim().isEmpty ? 'Value' : f.value.text.trim(),
                namePosition: f.namePosition,
                valuePosition: f.valuePosition,
                nameSize: f.nameSize,
                valueSize: f.valueSize,
              ),
          ],
          onMoved: _submitting
              ? null
              : (index, isName, position) => setState(() {
                    if (isName) {
                      shown[index].namePosition = position;
                    } else {
                      shown[index].valuePosition = position;
                    }
                  }),
          onResized: _submitting
              ? null
              : (width, height) => setState(() {
                    _cardWidth = width;
                    _cardHeight = height;
                  }),
        ),
      ),
      Row(
        children: [
          Expanded(
            child: Text(
              'Drag a name or value to place it, tap it to change its text '
              'size. Drag the corner to resize the card.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
            ),
          ),
          TextButton(
            onPressed: _submitting ||
                    (_cardWidth == defaultCardWidth &&
                        _cardHeight == defaultCardHeight)
                ? null
                : () => setState(() {
                      _cardWidth = defaultCardWidth;
                      _cardHeight = defaultCardHeight;
                    }),
            child: const Text('Reset size'),
          ),
        ],
      ),
      if (selected != null && selectedIndex >= 0)
        Row(
          children: [
            Text(_selectedIsName ? 'Name size' : 'Value size',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
            Expanded(
              child: Slider(
                min: minTextSize,
                max: maxTextSize,
                activeColor: const Color(0xFF1E293B),
                value: _selectedIsName ? selected.nameSize : selected.valueSize,
                onChanged: _submitting
                    ? null
                    : (v) => setState(() {
                          if (_selectedIsName) {
                            selected.nameSize = v;
                          } else {
                            selected.valueSize = v;
                          }
                        }),
              ),
            ),
          ],
        ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final color in cardColors)
            Tooltip(
              message: 'Card colour',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _submitting
                    ? null
                    : () => setState(() => _cardColor = color),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(color),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: color == _cardColor
                          ? const Color(0xFF1E293B)
                          : Colors.grey.shade300,
                      width: color == _cardColor ? 3 : 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),
    ];
  }

  void _showSnack(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), backgroundColor: color));
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.lock_outline, size: 16, color: Colors.grey.shade500),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Everything here is encrypted on this phone before '
                    'saving.',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (!_isPaper) ..._buildCard(),
            _label('Document Name'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: _decoration('e.g. PAN Card'),
              validator: _required('Enter the document name'),
            ),
            const SizedBox(height: 16),
            _label('Type'),
            const SizedBox(height: 6),
            DropdownButtonFormField<int>(
              initialValue: _type,
              isExpanded: true,
              decoration: _decoration(''),
              items: const [
                DropdownMenuItem(
                  value: DocumentType.card,
                  child: Text('Card (name and value fields)'),
                ),
                DropdownMenuItem(
                  value: DocumentType.paper,
                  child: Text('Paper (link to the document)'),
                ),
              ],
              onChanged: _submitting
                  ? null
                  : (v) => setState(() => _type = v ?? _type),
            ),
            const SizedBox(height: 16),
            if (_isPaper) ..._buildLink() else ..._buildFields(),
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E293B),
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: Colors.grey.shade300,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  elevation: 0,
                ),
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.lock_outline, size: 18),
                label: const Text('Save Securely',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildLink() => [
        _label('Link'),
        const SizedBox(height: 6),
        TextFormField(
          controller: _linkController,
          keyboardType: TextInputType.url,
          autocorrect: false,
          maxLines: null,
          decoration: _decoration('https://...'),
          validator: _required('Enter the link to the document'),
        ),
      ];

  List<Widget> _buildFields() => [
        ..._buildSideFields(back: false),
        const SizedBox(height: 12),
        ..._buildSideFields(back: true),
      ];

  /// The detail rows of one side of the card, and its Add button.
  List<Widget> _buildSideFields({required bool back}) => [
        _label(back ? 'Back Details' : 'Front Details'),
        const SizedBox(height: 6),
        for (final field in _fieldsOn(back: back))
          Padding(
            // Keyed by the row so removing one keeps the others' text.
            key: ObjectKey(field),
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    controller: field.name,
                    textCapitalization: TextCapitalization.words,
                    decoration: _decoration('Name'),
                    validator: (v) {
                      final name = (v ?? '').trim().toLowerCase();
                      if (name.isEmpty) return 'Enter a name';
                      final same = _fieldsOn(back: back).where(
                          (f) => f.name.text.trim().toLowerCase() == name);
                      return same.length > 1 ? 'Already used' : null;
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: TextFormField(
                    controller: field.value,
                    decoration: _decoration('Value'),
                    validator: _required('Enter a value'),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  onPressed: _submitting || _fields.length == 1
                      ? null
                      : () => _removeField(field),
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                ),
              ],
            ),
          ),
        TextButton.icon(
          onPressed: _submitting ? null : () => _addField(back: back),
          icon: const Icon(Icons.add, size: 18),
          label: Text(back ? 'Add back detail' : 'Add front detail'),
        ),
      ];

  FormFieldValidator<String> _required(String message) =>
      (v) => (v ?? '').trim().isEmpty ? message : null;

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Color(0xFF374151),
        ),
      );

  InputDecoration _decoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey.shade400),
      );
}

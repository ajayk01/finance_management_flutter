import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Card size is stored in percent of the width available to the card, so a
/// layout looks the same on every screen. The default is the shape of a
/// standard ID / credit card (85.6 x 54 mm).
const defaultCardWidth = 100.0;
const defaultCardHeight = 63.0;
const minCardWidth = 50.0;
const maxCardWidth = 100.0;
const minCardHeight = 30.0;
const maxCardHeight = 140.0;

/// Text sizes are font sizes on a 340-wide card; they scale with the card.
const defaultNameSize = 10.0;
const defaultValueSize = 14.0;
const minTextSize = 6.0;
const maxTextSize = 30.0;

/// Card colours (0xAARRGGBB) the user can pick from; the first is the
/// default.
const cardColors = [
  0xFF1E293B,
  0xFF111827,
  0xFF64748B,
  0xFF3730A3,
  0xFF0369A1,
  0xFF145A5C,
  0xFF15803D,
  0xFFB45309,
  0xFFB91C1C,
  0xFFBE185D,
  0xFF86198F,
  0xFFE2E8F0,
];
const defaultCardColor = 0xFF1E293B;

/// Where detail [index]'s name and value start on a card until the user
/// moves them: rows of four down the left half, then the right half.
/// Positions are fractions (0 to 1) of the card's width and height.
(Offset name, Offset value) defaultCardPositions(int index) {
  final x = 0.06 + (index ~/ 4 % 2) * 0.48;
  final y = 0.07 + (index % 4) * 0.22;
  return (Offset(x, y), Offset(x, y + 0.075));
}

/// One detail on a card: its two texts, the side of the card it is on, and
/// where each text sits (top-left corner, as fractions of the card's width
/// and height).
class DocumentCardField {
  const DocumentCardField({
    required this.name,
    required this.value,
    required this.namePosition,
    required this.valuePosition,
    this.back = false,
    this.nameSize = defaultNameSize,
    this.valueSize = defaultValueSize,
  });

  final String name;
  final String value;

  /// True when the detail is on the back of the card.
  final bool back;
  final Offset namePosition;
  final Offset valuePosition;
  final double nameSize;
  final double valueSize;
}

/// Front / Back switch for the side of the card being shown.
class CardSideToggle extends StatelessWidget {
  const CardSideToggle(
      {super.key, required this.back, required this.onChanged});

  final bool back;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<bool>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          selectedBackgroundColor: const Color(0xFF1E293B),
          selectedForegroundColor: Colors.white,
        ),
        segments: const [
          ButtonSegment(value: false, label: Text('Front')),
          ButtonSegment(value: true, label: Text('Back')),
        ],
        selected: {back},
        onSelectionChanged: (s) => onChanged(s.first),
      );
}

/// One side of a card-type document drawn as a card; [fields] are the
/// details of the side being shown.
///
/// With [onMoved] / [onResized] it is editable: every name and value can be
/// dragged around inside the card (touching one also selects it, see
/// [onSelected]), and the corner handle resizes it. With neither it is
/// read-only, and long-pressing a value calls [onCopy].
class DocumentCard extends StatelessWidget {
  const DocumentCard({
    super.key,
    required this.width,
    required this.height,
    required this.fields,
    this.color = defaultCardColor,
    this.selected,
    this.onSelected,
    this.onMoved,
    this.onResized,
    this.onCopy,
  });

  /// Card size in percent of the available width.
  final double width;
  final double height;
  final List<DocumentCardField> fields;

  /// Card colour as 0xAARRGGBB; the text is white or dark to stay readable.
  final int color;

  /// The highlighted text: detail index, and true for its name / false for
  /// its value.
  final (int index, bool isName)? selected;

  /// The name (or value) of detail [index] was touched.
  final void Function(int index, bool isName)? onSelected;

  /// The name (or value) of detail [index] was dragged to [position].
  final void Function(int index, bool isName, Offset position)? onMoved;
  final void Function(double width, double height)? onResized;
  final void Function(String name, String value)? onCopy;

  // Extra touch area around each text.
  static const _grab = 6.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth;
      final size = Size(available * width / 100, available * height / 100);
      // Text grows with the screen so the layout keeps its proportions.
      final scale = available / 340;
      final base = Color(color);
      final hsl = HSLColor.fromColor(base);
      Color lighter(double by) =>
          hsl.withLightness((hsl.lightness + by).clamp(0.0, 1.0)).toColor();
      // White text on a dark card, dark text on a light one.
      final ink = ThemeData.estimateBrightnessForColor(base) == Brightness.dark
          ? Colors.white
          : const Color(0xFF1E293B);
      TextStyle nameStyle(DocumentCardField f) => TextStyle(
            color: ink.withValues(alpha: 0.7),
            fontSize: f.nameSize * scale,
            letterSpacing: 0.8,
          );
      TextStyle valueStyle(DocumentCardField f) => TextStyle(
            color: ink,
            fontSize: f.valueSize * scale,
            fontWeight: FontWeight.w600,
          );

      return Center(
        child: SizedBox.fromSize(
          size: size,
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [base, lighter(0.08), lighter(0.16)],
                    ),
                  ),
                ),
              ),
              for (final (i, f) in fields.indexed) ...[
                _text(context, size, f.name, nameStyle(f), f.namePosition,
                    ink: ink,
                    selected: selected == (i, true),
                    onSelect:
                        onSelected == null ? null : () => onSelected!(i, true),
                    onMove:
                        onMoved == null ? null : (p) => onMoved!(i, true, p)),
                _text(context, size, f.value, valueStyle(f), f.valuePosition,
                    ink: ink,
                    selected: selected == (i, false),
                    onSelect:
                        onSelected == null ? null : () => onSelected!(i, false),
                    onMove:
                        onMoved == null ? null : (p) => onMoved!(i, false, p),
                    onLongPress:
                        onCopy == null ? null : () => onCopy!(f.name, f.value)),
              ],
              if (onResized != null)
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: _DragArea(
                    origin: Offset(width, height),
                    onDrag: (start, moved) => onResized!(
                      // The card is centred, so it grows on both sides.
                      (start.dx + 2 * moved.dx / available * 100)
                          .clamp(minCardWidth, maxCardWidth),
                      (start.dy + moved.dy / available * 100)
                          .clamp(minCardHeight, maxCardHeight),
                    ),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: ink,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(12),
                          bottomRight: Radius.circular(16),
                        ),
                      ),
                      child: Icon(Icons.open_in_full, size: 16, color: base),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  /// One text, kept fully inside the card whatever its saved position.
  Widget _text(
    BuildContext context,
    Size card,
    String text,
    TextStyle style,
    Offset position, {
    required Color ink,
    bool selected = false,
    VoidCallback? onSelect,
    ValueChanged<Offset>? onMove,
    VoidCallback? onLongPress,
  }) {
    final painter = TextPainter(
      // Same inherited style the Text below is drawn with.
      text: TextSpan(
          text: text, style: DefaultTextStyle.of(context).style.merge(style)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: card.width);
    final textSize = painter.size;
    painter.dispose();
    final maxLeft = math.max(0.0, card.width - textSize.width);
    final maxTop = math.max(0.0, card.height - textSize.height);
    final left = (position.dx * card.width).clamp(0.0, maxLeft);
    final top = (position.dy * card.height).clamp(0.0, maxTop);

    Widget child = Padding(
      padding: const EdgeInsets.all(_grab),
      child: Text(text,
          style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    if (onMove != null) {
      child = _DragArea(
        origin: Offset(left, top),
        onStart: onSelect,
        onDrag: (start, moved) => onMove(Offset(
          (start.dx + moved.dx).clamp(0.0, maxLeft) / card.width,
          (start.dy + moved.dy).clamp(0.0, maxTop) / card.height,
        )),
        child: DecoratedBox(
          // Faint outline: shows the text can be picked up; solid when it
          // is the selected one.
          decoration: BoxDecoration(
            border: Border.all(
              color: ink.withValues(alpha: selected ? 0.9 : 0.24),
              width: selected ? 1.5 : 1,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          child: child,
        ),
      );
    } else if (onLongPress != null) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: onLongPress,
        child: child,
      );
    }
    return Positioned(
      left: left - _grab,
      top: top - _grab,
      width: textSize.width + 2 * _grab + 1,
      child: child,
    );
  }
}

/// Reports finger movement over [child] from the first pixel, so a drag
/// here moves the text / resizes the card instead of scrolling the page.
///
/// [onDrag] gets [origin] as it was when the drag began plus the whole
/// distance moved since, so no movement is lost when several touch events
/// arrive between two frames.
class _DragArea extends StatefulWidget {
  const _DragArea({
    required this.origin,
    required this.onDrag,
    required this.child,
    this.onStart,
  });

  /// Called when the finger touches down.
  final VoidCallback? onStart;
  final Offset origin;
  final void Function(Offset start, Offset moved) onDrag;
  final Widget child;

  @override
  State<_DragArea> createState() => _DragAreaState();
}

class _DragAreaState extends State<_DragArea> {
  Offset _start = Offset.zero;
  Offset _moved = Offset.zero;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _ImmediatePanRecognizer:
              GestureRecognizerFactoryWithHandlers<_ImmediatePanRecognizer>(
            _ImmediatePanRecognizer.new,
            (recognizer) => recognizer
              ..dragStartBehavior = DragStartBehavior.down
              ..onStart = (_) {
                _start = widget.origin;
                _moved = Offset.zero;
                widget.onStart?.call();
              }
              ..onUpdate = (details) {
                _moved += details.delta;
                widget.onDrag(_start, _moved);
              },
          ),
        },
        child: widget.child,
      );
}

/// A pan recognizer that claims the touch at once; a normal one loses
/// vertical drags to the scroll view around it.
class _ImmediatePanRecognizer extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

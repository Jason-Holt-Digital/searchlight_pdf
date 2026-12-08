import 'dart:math' as math;

import 'package:searchlight_pdf/src/page_text.dart';

/// A rectangle in PDF page coordinates: origin at the bottom left, y up, so
/// [top] is at least [bottom]. The unit is points, as PDF engines report
/// character boxes.
final class PageRect {
  /// Creates a rectangle from its edges.
  const PageRect(this.left, this.top, this.right, this.bottom);

  /// Left edge.
  final double left;

  /// Top edge, at least [bottom].
  final double top;

  /// Right edge.
  final double right;

  /// Bottom edge.
  final double bottom;

  double get _width => right - left;
  double get _height => top - bottom;
  bool get _isEmpty => left >= right || top <= bottom;

  PageRect _merge(PageRect other) => PageRect(
    math.min(left, other.left),
    math.max(top, other.top),
    math.max(right, other.right),
    math.min(bottom, other.bottom),
  );

  @override
  bool operator ==(Object other) =>
      other is PageRect &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'PageRect($left, $top, $right, $bottom)';
}

/// The line boxes of each match in [matches], a hit's ranges by field name
/// on a page normalized as [page], whose raw text is laid out as [lines].
///
/// Reads the `text` and `alt` fields of `PdfPageRecord` hits and
/// ignores other fields. Returns one list per match, ordered by position on
/// the page, with one box per line the match spans. A match in `alt` marks
/// each split word it touches whole, both halves, with one list per word. A
/// match that lies inside another, such as `grid` in `alt` within
/// `gridbased` in `text`, is left out, one that overlaps an earlier match
/// is marked only past it, and ranges that do not fit the text are left out,
/// as when the PDF changed after it was indexed.
List<List<PageRect>> matchBoxes(
  NormalizedPageText page,
  PageTextLines lines,
  Map<String, List<({int start, int end})>> matches,
) {
  bool fits(({int start, int end}) r, String field) =>
      r.start >= 0 && r.start < r.end && r.end <= field.length;
  final raw = [
    for (final r in matches['text'] ?? const <({int start, int end})>[])
      if (fits(r, page.text)) page.rawRange(r.start, r.end),
    for (final r in matches['alt'] ?? const <({int start, int end})>[])
      if (fits(r, page.alt)) ...page.altRawRanges(r.start, r.end),
  ]..sort((a, b) => a.start != b.start ? a.start - b.start : b.end - a.end);
  final result = <List<PageRect>>[];
  var coveredTo = -1;
  for (final range in raw) {
    if (range.end <= coveredTo) continue;
    final boxes = lines.boxes(math.max(range.start, coveredTo), range.end);
    coveredTo = range.end;
    if (boxes.isNotEmpty) result.add(boxes);
  }
  return result;
}

/// The lines of a page's raw text: the line of each character that has a
/// box, and the bounds of each line.
///
/// Lines run across the page or, for text set sideways as in a rotated
/// table, up or down it.
final class PageTextLines {
  /// Finds the lines of [rawText], whose characters are boxed by
  /// [charRects], index for index.
  factory PageTextLines(String rawText, List<PageRect> charRects) {
    final lineOf = List<int?>.filled(rawText.length, null);
    final bounds = <PageRect>[];
    final vertical = <bool?>[];
    var lineBreak = true;
    final count = math.min(rawText.length, charRects.length);
    for (var i = 0; i < count; i++) {
      final unit = rawText.codeUnitAt(i);
      if (unit == 0x0A || unit == 0x0D) {
        lineBreak = true;
        continue;
      }
      final rect = charRects[i];
      if (unit <= 0x20 || rect._isEmpty) continue;
      // Not every wrapped line ends in a line break, so a character that does
      // not continue the line also starts a new one.
      var along = lineBreak ? null : _along(bounds.last, vertical.last, rect);
      // A character above or below a line of one character may instead
      // start the next line, as with tight line spacing, so the line is set
      // sideways only when the character after continues it too.
      if (along == true && vertical.last == null) {
        final next = i + 1 < count && rawText.codeUnitAt(i + 1) > 0x20
            ? charRects[i + 1]
            : null;
        if (next == null ||
            next._isEmpty ||
            _along(bounds.last._merge(rect), true, next) != true) {
          along = null;
        }
      }
      if (along == null) {
        bounds.add(rect);
        vertical.add(null);
      } else {
        bounds.last = bounds.last._merge(rect);
        vertical.last = along;
      }
      lineOf[i] = bounds.length - 1;
      lineBreak = false;
    }
    return PageTextLines._(charRects, lineOf, bounds, vertical);
  }

  PageTextLines._(this._charRects, this._lineOf, this._bounds, this._vertical);

  final List<PageRect> _charRects;

  /// The line of each character, null for spaces, line breaks and
  /// characters without a box.
  final List<int?> _lineOf;

  final List<PageRect> _bounds;

  /// Whether each line runs up or down the page; null for a line of one
  /// character.
  final List<bool?> _vertical;

  /// One box per line that the raw text from [start] to [end] spans, along
  /// its characters and across the full thickness of the line.
  List<PageRect> boxes(int start, int end) {
    final boxes = <PageRect>[];
    int? boxLine;
    for (var i = math.max(0, start); i < math.min(end, _lineOf.length); i++) {
      final line = _lineOf[i];
      if (line == null) continue;
      final char = _charRects[i];
      final bounds = _bounds[line];
      final box = _vertical[line] == true
          ? PageRect(bounds.left, char.top, bounds.right, char.bottom)
          : PageRect(char.left, bounds.top, char.right, bounds.bottom);
      if (line == boxLine) {
        boxes.last = boxes.last._merge(box);
      } else {
        boxes.add(box);
        boxLine = line;
      }
    }
    return boxes;
  }

  /// Whether [char] continues [line] up or down the page (true) or across
  /// it (false), or null when it starts a new line. [vertical] is the line's
  /// direction so far, null while it holds one character.
  static bool? _along(PageRect line, bool? vertical, PageRect char) {
    final acrossY = _overlap(line.bottom, line.top, char.bottom, char.top);
    if (vertical != true &&
        acrossY >= math.min(line._height, char._height) / 2) {
      return false;
    }
    if (vertical == false) return null;
    final thickness = math.min(line._width, char._width);
    final acrossX = _overlap(line.left, line.right, char.left, char.right);
    if (acrossX < thickness / 2) return null;
    return true;
  }

  static double _overlap(double a0, double a1, double b0, double b1) =>
      math.min(a1, b1) - math.max(a0, b0);
}

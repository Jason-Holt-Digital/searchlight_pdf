import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:test/test.dart';

typedef _Char = (String, PageRect);

const _none = PageRect(0, 0, 0, 0);

/// [text] set left to right from x = [left], 10pt per character, each box
/// from [baseline] up to [baseline] + 10, or + [top] for the character at
/// that index.
List<_Char> _across(
  String text, {
  required double baseline,
  double left = 0,
  Map<int, double> top = const {},
}) => [
  for (var c = 0; c < text.length; c++)
    (
      text[c],
      PageRect(
        left + 10 * c,
        baseline + (top[c] ?? 10),
        left + 10 * c + 10,
        baseline,
      ),
    ),
];

/// [text] set sideways, reading up the page from y = [bottom], 8pt per
/// character, each box from x = [left] to [left] + 10, or + [width] for the
/// character at that index.
List<_Char> _up(
  String text, {
  required double left,
  required double bottom,
  Map<int, double> width = const {},
}) => [
  for (var c = 0; c < text.length; c++)
    (
      text[c],
      PageRect(
        left,
        bottom + 8 * c + 8,
        left + (width[c] ?? 10),
        bottom + 8 * c,
      ),
    ),
];

/// A page whose [lines] are joined by `\r\n` without boxes, as pdfium
/// reports them.
({String raw, List<PageRect> rects}) _page(List<List<_Char>> lines) {
  final chars = [
    for (final (i, line) in lines.indexed) ...[
      if (i > 0) ...[('\r', _none), ('\n', _none)],
      ...line,
    ],
  ];
  return (
    raw: chars.map((c) => c.$1).join(),
    rects: [for (final c in chars) c.$2],
  );
}

List<List<PageRect>> _boxes(
  ({String raw, List<PageRect> rects}) page, {
  List<({int start, int end})> text = const [],
  List<({int start, int end})> alt = const [],
}) => matchBoxes(
  normalizePdfPageText(page.raw),
  PageTextLines(page.raw, page.rects),
  {'text': text, 'alt': alt},
);

void main() {
  group('matchBoxes', () {
    group('a word split by a hyphen across two lines', () {
      final page = _page([
        _across('the ele\u0002', baseline: 700),
        _across('ments here', baseline: 680),
      ]);
      const firstHalf = PageRect(40, 710, 70, 700);
      const secondHalf = PageRect(0, 690, 50, 680);

      test('is normalized as one word with its parts in alt', () {
        final text = normalizePdfPageText(page.raw);
        expect(text.text, 'the elements here');
        expect(text.alt, 'ele ments');
      });

      test('marks both halves for a match in text', () {
        expect(_boxes(page, text: [(start: 4, end: 12)]), [
          [firstHalf, secondHalf],
        ]);
      });

      test('marks both halves for a match over both parts in alt', () {
        expect(_boxes(page, alt: [(start: 0, end: 9)]), [
          [firstHalf, secondHalf],
        ]);
      });

      test('marks both halves for a match on one part in alt', () {
        expect(_boxes(page, alt: [(start: 0, end: 3)]), [
          [firstHalf, secondHalf],
        ]);
        expect(_boxes(page, alt: [(start: 4, end: 9)]), [
          [firstHalf, secondHalf],
        ]);
      });

      test('leaves out a part in alt inside the word matched in text', () {
        expect(
          _boxes(page, text: [(start: 4, end: 12)], alt: [(start: 0, end: 3)]),
          [
            [firstHalf, secondHalf],
          ],
        );
      });
    });

    test('a match in alt over two split words marks only those words', () {
      final page = _page([
        _across('the ele\u0002', baseline: 700),
        _across('ments here', baseline: 680),
        _across('and a grid\u0002', baseline: 500),
        _across('based map', baseline: 480),
      ]);
      expect(normalizePdfPageText(page.raw).alt, 'ele ments grid based');

      // "ments grid"
      expect(_boxes(page, alt: [(start: 4, end: 14)]), [
        [const PageRect(40, 710, 70, 700), const PageRect(0, 690, 50, 680)],
        [const PageRect(60, 510, 100, 500), const PageRect(0, 490, 50, 480)],
      ]);
    });

    test('marks a match that overlaps an earlier one only past it', () {
      final page = _page([_across('dragon', baseline: 700)]);

      expect(_boxes(page, text: [(start: 0, end: 4), (start: 2, end: 6)]), [
        [const PageRect(0, 710, 40, 700)],
        [const PageRect(40, 710, 60, 700)],
      ]);
    });

    test('a ligature glyph is marked whole for every letter it holds', () {
      // e, then the ffi glyph 20pt wide, then cient.
      final page = _page([
        [
          ('e', const PageRect(0, 710, 10, 700)),
          ('\uFB03', const PageRect(10, 710, 30, 700)),
          for (final (i, c) in 'cient'.split('').indexed)
            (c, PageRect(30.0 + 10 * i, 710, 40.0 + 10 * i, 700)),
        ],
      ]);
      expect(normalizePdfPageText(page.raw).text, 'efficient');

      expect(_boxes(page, text: [(start: 0, end: 9)]), [
        [const PageRect(0, 710, 80, 700)],
      ]);
      // "icient" starts inside the glyph.
      expect(_boxes(page, text: [(start: 3, end: 9)]), [
        [const PageRect(10, 710, 80, 700)],
      ]);
    });

    test('two letters drawn as one glyph share its box', () {
      final page = _page([
        [
          ('f', const PageRect(0, 710, 20, 700)),
          ('i', const PageRect(0, 710, 20, 700)),
          ('r', const PageRect(20, 710, 30, 700)),
          ('e', const PageRect(30, 710, 40, 700)),
        ],
      ]);

      expect(_boxes(page, text: [(start: 0, end: 4)]), [
        [const PageRect(0, 710, 40, 700)],
      ]);
      expect(_boxes(page, text: [(start: 1, end: 4)]), [
        [const PageRect(0, 710, 40, 700)],
      ]);
    });

    test('letter-spaced capitals are marked from first to last letter', () {
      final page = _page([_across('C O M B A T rules', baseline: 700)]);
      expect(normalizePdfPageText(page.raw).text, 'COMBAT rules');

      expect(_boxes(page, text: [(start: 0, end: 6), (start: 7, end: 12)]), [
        [const PageRect(0, 710, 110, 700)],
        [const PageRect(120, 710, 170, 700)],
      ]);
      // "MBA"
      expect(_boxes(page, text: [(start: 2, end: 5)]), [
        [const PageRect(40, 710, 90, 700)],
      ]);
    });

    group('text set sideways on the page, as in a rotated table', () {
      // Two lines reading up the page; the lower-case letters of "Table"
      // are 7pt thick, the rest 10pt.
      final page = _page([
        [
          ..._up(
            'Table 1 ',
            left: 100,
            bottom: 200,
            width: {1: 7, 2: 7, 3: 7, 4: 7},
          ),
          ..._up('Roll', left: 115, bottom: 200),
        ],
      ]);

      test('is normalized in reading order', () {
        expect(normalizePdfPageText(page.raw).text, 'Table 1 Roll');
      });

      test('gives a match one box along its line', () {
        expect(_boxes(page, text: [(start: 0, end: 5)]), [
          [const PageRect(100, 240, 110, 200)],
        ]);
      });

      test('makes a box as thick as its line', () {
        expect(_boxes(page, text: [(start: 1, end: 5)]), [
          [const PageRect(100, 240, 110, 208)],
        ]);
      });

      test('starts a new line at the next line over', () {
        expect(_boxes(page, text: [(start: 0, end: 12)]), [
          [
            const PageRect(100, 256, 110, 200),
            const PageRect(115, 232, 125, 200),
          ],
        ]);
      });
    });

    group('two columns', () {
      // The F of "Fire" rises 4pt above the rest of its line.
      final page = _page([
        _across('Fire bolt', baseline: 700, top: {0: 14}),
        _across('hurts', baseline: 680),
        _across('Ice storm', baseline: 700, left: 300),
        _across('slows', baseline: 680, left: 300),
      ]);

      test('are normalized one column after the other', () {
        expect(
          normalizePdfPageText(page.raw).text,
          'Fire bolt hurts Ice storm slows',
        );
      });

      test('keep a line of one column apart from the line level with it', () {
        expect(_boxes(page, text: [(start: 5, end: 9), (start: 20, end: 25)]), [
          [const PageRect(50, 714, 90, 700)],
          [const PageRect(340, 710, 390, 700)],
        ]);
      });

      test('mark a match from one column into the next on each line', () {
        expect(_boxes(page, text: [(start: 10, end: 19)]), [
          [const PageRect(0, 690, 50, 680), const PageRect(300, 710, 330, 700)],
        ]);
      });
    });

    test('starts a new line where the text moves down without a break', () {
      const page = (
        raw: 'ab',
        rects: [PageRect(0, 710, 10, 700), PageRect(0, 690, 10, 680)],
      );

      expect(_boxes(page, text: [(start: 0, end: 2)]), [
        [const PageRect(0, 710, 10, 700), const PageRect(0, 690, 10, 680)],
      ]);
    });

    test('keeps tightly spaced lines across the page without a break', () {
      // A line of one character, then the next line 1pt below it.
      final chars = [
        ..._across('a', baseline: 700),
        (' ', _none),
        ..._across('bc', baseline: 689),
      ];
      final page = (
        raw: chars.map((c) => c.$1).join(),
        rects: [for (final c in chars) c.$2],
      );

      expect(_boxes(page, text: [(start: 0, end: 4)]), [
        [const PageRect(0, 710, 10, 700), const PageRect(0, 699, 20, 689)],
      ]);
    });

    test('leaves out ranges that do not fit the text and other fields', () {
      final page = _page([_across('dragon', baseline: 700)]);

      expect(
        matchBoxes(
          normalizePdfPageText(page.raw),
          PageTextLines(page.raw, page.rects),
          {
            'text': [(start: 0, end: 6), (start: 4, end: 12)],
            'alt': [(start: 0, end: 1)],
            'title': [(start: 0, end: 2)],
          },
        ),
        [
          [const PageRect(0, 710, 60, 700)],
        ],
      );
    });
  });
}

import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:test/test.dart';

void main() {
  group('normalizePdfPageText', () {
    test('rejoins a word pdfium split across a line', () {
      final page = normalizePdfPageText('the ele\u0002\r\nments of magic');

      expect(page.text, 'the elements of magic');
      expect(page.alt, 'ele ments');
    });

    test('rejoins a hyphenated compound and keeps its parts as terms', () {
      final page = normalizePdfPageText('a grid\u0002based map');

      expect(page.text, 'a gridbased map');
      expect(page.alt, 'grid based');
    });

    test('keeps every split part of a word broken twice', () {
      final page = normalizePdfPageText('non\u0002player\u0002character');

      expect(page.text, 'nonplayercharacter');
      expect(page.alt, 'non player nonplayer character');
    });

    test('rejoins a word split by a soft hyphen and drops a stray one', () {
      final page = normalizePdfPageText(
        'co\u00ADoperate ele\u00AD\nments 4\u00AD2',
      );

      expect(page.text, 'cooperate elements 42');
      expect(page.alt, 'co operate ele ments');
    });

    test('treats a hyphen mark between non-letters as a space', () {
      expect(normalizePdfPageText('me\u00028 d\u000212').text, 'me 8 d 12');
    });

    test('collapses letter-spaced capitals', () {
      expect(
        normalizePdfPageText(
          'A D V E N T U R O U S\r\nC O M M U N I T Y Rules',
        ).text,
        'ADVENTUROUS COMMUNITY Rules',
      );
    });

    test('leaves short runs of single capitals alone', () {
      expect(normalizePdfPageText('roll A B C').text, 'roll A B C');
    });

    test('expands ligatures and straightens apostrophes', () {
      expect(
        normalizePdfPageText('e\uFB03cient spell\u2019s \uFB01re').text,
        "efficient spell's fire",
      );
    });

    test('collapses line breaks, odd spaces and control characters', () {
      expect(
        normalizePdfPageText(
          '  Oracle.\r\n\u008a You\u00a0ask\t the\u2009GM \r\n',
        ).text,
        'Oracle. You ask the GM',
      );
    });

    test('returns empty text for a page without text', () {
      final page = normalizePdfPageText(' \r\n ');

      expect(page.text, isEmpty);
      expect(page.alt, isEmpty);
      expect(page.rawRange(0, 0), (start: 0, end: 0));
    });

    test('maps a range in the normalized text back to the raw text', () {
      const raw = 'The ele\u0002\r\nments, e\uFB03cient';
      final page = normalizePdfPageText(raw);

      final elements = page.text.indexOf('elements');
      final range = page.rawRange(elements, elements + 'elements'.length);
      expect(raw.substring(range.start, range.end), 'ele\u0002\r\nments');

      final efficient = page.text.indexOf('efficient');
      final lig = page.rawRange(efficient, efficient + 'efficient'.length);
      expect(raw.substring(lig.start, lig.end), 'e\uFB03cient');
    });

    test('maps a range in alt to the whole split words it touches', () {
      const raw = 'a non\u0002player\u0002\r\ncharacter';
      final page = normalizePdfPageText(raw);
      expect(page.alt, 'non player nonplayer character');

      List<String> rawOf(String part) {
        final at = page.alt.indexOf(part);
        return [
          for (final r in page.altRawRanges(at, at + part.length))
            raw.substring(r.start, r.end),
        ];
      }

      expect(rawOf('player'), ['non\u0002player']);
      expect(rawOf('character'), ['non\u0002player\u0002\r\ncharacter']);
      expect(rawOf('player non'), [
        'non\u0002player',
        'non\u0002player\u0002\r\ncharacter',
      ]);
    });
  });
}

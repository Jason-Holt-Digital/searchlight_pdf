import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

/// Page text as a PDF engine returns it. pdfium marks a word split across
/// a line with U+0002; an app reads this from its engine, such as pdfrx.
final class ListTextSource implements PdfTextSource {
  ListTextSource(this.pages);

  final List<String> pages;

  @override
  int get pageCount => pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async => pages[pageNumber - 1];
}

Future<void> main() async {
  final source = ListTextSource([
    'C O M B A T\r\nRoll for initiative.',
    'The ele\u0002\r\nments of a grid\u0002based map.',
  ]);

  final db = Searchlight.create(schema: PdfPageRecord.schema);
  final pages = <String, PdfPageRecord>{};
  await for (final record in readPdfPages(source, documentId: 'rules')) {
    db.insert(record.toSearchlightRecord());
    pages[record.id] = record;
  }

  // "based" is found through alt, which keeps both parts of "grid-based".
  for (final words in ['combat', 'elements', 'based']) {
    final result = db.search(
      query: Query.parse(words),
      properties: const ['text', 'alt'],
    );
    for (final hit in result.hits) {
      final page = pages[hit.id]!;
      print('$words: page ${page.page}, "${page.text.text}"');
      // Raw-text ranges index the engine's character boxes, for
      // highlighting with matchBoxes or PageTextLines.boxes.
      final raw = [
        for (final m in hit.matches['text'] ?? const [])
          page.text.rawRange(m.start, m.end),
        for (final m in hit.matches['alt'] ?? const [])
          ...page.text.altRawRanges(m.start, m.end),
      ];
      print(
        '  raw text ranges: ${[for (final r in raw) '${r.start}-${r.end}']}',
      );
    }
  }
}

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

  // PdfPageIndex.disk(directory) stores the same pages on disk instead.
  final pages = PdfPageIndex.memory();
  await pages.index(source, bookId: 'rules').drain<void>();
  final search = SearchIndex([pages.retriever]);

  // "based" is found through alt, which keeps both parts of "grid-based".
  for (final words in ['combat', 'elements', 'based']) {
    for (final hit in search.search(Query.parse(words)).hits) {
      final page = hit.page!;
      print('$words: page $page, "${pages.pageText('rules', page)!['text']}"');
      // Raw-text ranges index the engine's character boxes, for
      // highlighting with matchBoxes or PageTextLines.boxes.
      final text = normalizePdfPageText(await source.loadPageText(page));
      final raw = [
        for (final m in hit.matches['text'] ?? const [])
          text.rawRange(m.start, m.end),
        for (final m in hit.matches['alt'] ?? const [])
          ...text.altRawRanges(m.start, m.end),
      ];
      print(
        '  raw text ranges: ${[for (final r in raw) '${r.start}-${r.end}']}',
      );
    }
  }
}

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:test/test.dart';

final class _Pages implements PdfTextSource {
  _Pages(this.pages);

  final List<String> pages;

  @override
  int get pageCount => pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async => pages[pageNumber - 1];
}

// Runs on the VM and compiled to JavaScript, as on the web.
void main() {
  test('the memory index finds pages', () async {
    final pages = PdfPageIndex.memory();
    await pages
        .index(_Pages(['', 'Fear the grid\u0002based map']), bookId: 'b')
        .drain<void>();
    final hits = SearchIndex([pages.retriever])
        .search(Query.parse('based'))
        .hits;
    expect([for (final h in hits) h.id], ['page:b:2']);
    expect(pages.pageText('b', 1), isNull);
  });

  test('the disk index is unsupported on the web', () {
    expect(() => PdfPageIndex.disk('pages'), throwsUnsupportedError);
  }, testOn: '!vm');
}

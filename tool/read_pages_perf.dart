import 'dart:convert';
import 'dart:io';

import 'package:searchlight_pdf/searchlight_pdf.dart';

/// Times reading every stored page of one book in 32-page batches.
///
///     dart run tool/read_pages_perf.dart BOOK.txt [OUT.json]
///
/// BOOK.txt is `pdftotext` output, pages split by form feeds. The book is
/// indexed into a temporary [PdfPageIndex.disk]; each run then opens the
/// index, lists the pages and reads them with `readPages`, 32 at a time.
/// The pages read are checked against `pageText`.
Future<void> main(List<String> args) async {
  final raw = File(args.first).readAsStringSync().split('\f');
  final tmp = Directory.systemTemp.createTempSync('read_pages_perf');
  try {
    await PdfPageIndex.disk(tmp.path)
        .index(_TextSource(raw), bookId: 'book')
        .drain<void>();
    final runs = <double>[];
    final pageTextRuns = <double>[];
    late int pageCount;
    for (var run = 0; run < 6; run++) {
      final index = PdfPageIndex.disk(tmp.path);
      final sw = Stopwatch()..start();
      final pages = index.pages('book');
      final read = <int, String>{};
      for (var i = 0; i < pages.length; i += PdfPageIndex.batchSize) {
        read.addAll(
          index.readPages('book', pages.skip(i).take(PdfPageIndex.batchSize)),
        );
      }
      final ms = sw.elapsedMicroseconds / 1000;
      final other = PdfPageIndex.disk(tmp.path);
      final sw2 = Stopwatch()..start();
      final viaPageText = {
        for (final page in pages) page: other.pageText('book', page)!['text'],
      };
      final ms2 = sw2.elapsedMicroseconds / 1000;
      if (read.length != pages.length ||
          pages.any((p) => read[p] != viaPageText[p])) {
        throw StateError('readPages differs from pageText');
      }
      pageCount = pages.length;
      if (run > 0) {
        runs.add(ms);
        pageTextRuns.add(ms2);
      }
    }
    runs.sort();
    pageTextRuns.sort();
    final report = {
      'command': 'read-pages-perf',
      'date': DateTime.now().toUtc().toIso8601String(),
      'book': File(args.first).uri.pathSegments.last,
      'pagesInFile': raw.length,
      'storedPages': pageCount,
      'machine': {
        'os': Platform.operatingSystemVersion,
        'cores': Platform.numberOfProcessors,
        'dart': Platform.version,
      },
      'readPagesMs': runs,
      'readPagesMedianMs': runs[runs.length ~/ 2],
      'pageTextMs': pageTextRuns,
      'pageTextMedianMs': pageTextRuns[pageTextRuns.length ~/ 2],
    };
    final json = const JsonEncoder.withIndent('  ').convert(report);
    if (args.length > 1) File(args[1]).writeAsStringSync('$json\n');
    stdout.writeln(json);
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

final class _TextSource implements PdfTextSource {
  _TextSource(this._pages);

  final List<String> _pages;

  @override
  int get pageCount => _pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async => _pages[pageNumber - 1];
}

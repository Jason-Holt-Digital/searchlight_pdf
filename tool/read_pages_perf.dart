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
    final pages = PdfPageIndex.disk(tmp.path).pages('book');
    // Each read opens a fresh index, so no run reuses another's open files.
    (double, Map<int, String?>) timed(
      Map<int, String?> Function(PdfPageIndex) read,
    ) {
      final index = PdfPageIndex.disk(tmp.path);
      final watch = Stopwatch()..start();
      final result = read(index);
      return (watch.elapsedMicroseconds / 1000, result);
    }

    Map<int, String?> batched(PdfPageIndex index) => {
      for (var i = 0; i < pages.length; i += PdfPageIndex.batchSize)
        ...index.readPages('book', pages.skip(i).take(PdfPageIndex.batchSize)),
    };
    Map<int, String?> onePerPage(PdfPageIndex index) => {
      for (final page in index.pages('book'))
        page: index.pageText('book', page)!['text'],
    };

    final samples = <Map<String, Object>>[];
    for (var run = 0; run < 6; run++) {
      // Alternate which read goes first so order effects show in the samples.
      final readPagesFirst = run.isEven;
      final first = timed(readPagesFirst ? batched : onePerPage);
      final second = timed(readPagesFirst ? onePerPage : batched);
      final (readMs, read) = readPagesFirst ? first : second;
      final (pageTextMs, viaPageText) = readPagesFirst ? second : first;
      if (read.length != pages.length ||
          pages.any((p) => read[p] != viaPageText[p])) {
        throw StateError('readPages differs from pageText');
      }
      if (run > 0) {
        samples.add({
          'first': readPagesFirst ? 'readPages' : 'pageText',
          'readPagesMs': readMs,
          'pageTextMs': pageTextMs,
        });
      }
    }
    final runs = [for (final s in samples) s['readPagesMs']! as double]..sort();
    final pageTextRuns = [for (final s in samples) s['pageTextMs']! as double]
      ..sort();
    final pageCount = pages.length;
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
      'samples': samples,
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

// Indexes a PDF with PdfPageIndex.disk into a temporary DiskCollection while
// another collection on the same folder searches it, and checks that the
// hit count only grows and ends at the final count.
//
// usage: dart build cli -t tool/index_pdf.dart -o build/index_pdf
//        PDFIUM_PATH=build/index_pdf/bundle/lib/libpdfium_dart.dylib \
//          build/index_pdf/bundle/bin/index_pdf [--query Q] FILE.pdf
//
// Page text is extracted through pdfrx in a child process (this program
// run with --pages-to-stdout) and streamed one page at a time, so this
// process's peak RSS holds the indexer and the Dart VM but no PDFium
// memory. The child's peak RSS is reported separately.
//
// Prints one JSON object. Exits 1 when the check fails.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

double _mb(int bytes) => (bytes / (1 << 20) * 10).round() / 10;

Future<void> main(List<String> args) async {
  switch (args) {
    case ['--pages-to-stdout', final path]:
      await _pagesToStdout(path);
    case ['--query', final q, final path]:
      exit(await _index(path, Query.parse(q)) ? 0 : 1);
    case [final path] when !path.startsWith('--'):
      exit(await _index(path, Query.parse('magic')) ? 0 : 1);
    default:
      stderr.writeln('usage: index_pdf [--query Q] FILE.pdf');
      exit(64);
  }
}

// Writes the page count, then each page's raw text, as one JSON value per
// line. Pipe backpressure keeps it at most a few pages ahead of the reader.
Future<void> _pagesToStdout(String path) async {
  await pdfrxInitialize();
  final document = await PdfDocument.openFile(path);
  stdout.writeln(document.pages.length);
  for (final page in document.pages) {
    stdout.writeln(jsonEncode((await page.loadText())?.fullText ?? ''));
  }
  await document.dispose();
  await stdout.flush();
  stderr.writeln(jsonEncode({'pdfiumChildMaxRssMb': _mb(ProcessInfo.maxRss)}));
}

final class _ChildTextSource implements PdfTextSource {
  _ChildTextSource(this.pageCount, this._lines);

  @override
  final int pageCount;
  final StreamIterator<String> _lines;
  var _next = 1;

  @override
  Future<String> loadPageText(int pageNumber) async {
    if (pageNumber != _next++) {
      throw StateError('pages are streamed in order; asked for $pageNumber');
    }
    if (!await _lines.moveNext()) throw StateError('child ended early');
    return jsonDecode(_lines.current) as String;
  }
}

Future<bool> _index(String path, Query query) async {
  final startRssMb = _mb(ProcessInfo.currentRss);
  final child = await Process.start(Platform.resolvedExecutable, [
    if (Platform.script.path.endsWith('.dart')) Platform.script.toFilePath(),
    '--pages-to-stdout',
    path,
  ]);
  final childErr = child.stderr.transform(utf8.decoder).join();
  final lines = StreamIterator(
    child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  if (!await lines.moveNext()) throw StateError(await childErr);
  final source = _ChildTextSource(int.parse(lines.current), lines);

  final temp = Directory.systemTemp.createTempSync('index_pdf_');
  try {
    final watch = Stopwatch()..start();
    final reader = DiskCollection.open(temp.path);
    final samples = <List<int>>[];
    // Searches on this isolate while batches are written on others.
    final timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      reader.refresh();
      samples.add([
        watch.elapsedMilliseconds,
        reader.search(query, limit: 1).total,
        ProcessInfo.currentRss >> 20,
      ]);
    });
    final batches = <List<Object>>[];
    await for (final p in PdfPageIndex.disk(
      temp.path,
    ).index(source, bookId: 'book')) {
      batches.add([
        watch.elapsedMilliseconds,
        p.pagesRead,
        p.searchablePages,
        p.complete,
      ]);
    }
    timer.cancel();
    final elapsedMs = watch.elapsedMilliseconds;
    final finalTotal = DiskCollection.open(temp.path)
        .search(query, limit: 1)
        .total;
    final childExitCode = await child.exitCode;
    final totals = [for (final s in samples) s[1]];
    final grows = [
      for (var i = 1; i < totals.length; i++) totals[i] >= totals[i - 1],
    ].every((b) => b);
    final distinct = totals.toSet().length;
    final ok =
        childExitCode == 0 &&
        grows &&
        distinct > 2 &&
        totals.last == finalTotal &&
        finalTotal > 0;
    final childStats = (await childErr)
        .split('\n')
        .firstWhere(
          (l) => l.contains('"pdfiumChildMaxRssMb"'),
          orElse: () => '{}',
        );
    stdout.writeln(
      jsonEncode({
        'pageCount': source.pageCount,
        'query': query.input,
        'finalTotal': finalTotal,
        'searchesDuringIndexing': samples.length,
        'distinctTotalsSeen': distinct,
        'totalsOnlyGrow': grows,
        'searchablePages': batches.last[2],
        'elapsedMs': elapsedMs,
        'startRssMb': startRssMb,
        'maxRssMb': _mb(ProcessInfo.maxRss),
        'childExitCode': childExitCode,
        ...jsonDecode(childStats) as Map,
        'check': ok ? 'PASS' : 'FAIL',
        'batches': batches,
        'samples': samples,
      }),
    );
    return ok;
  } finally {
    child.kill();
    temp.deleteSync(recursive: true);
  }
}

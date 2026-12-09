// Indexes a PDF with PdfPageIndex.disk, searches it, and maps each hit's match
// ranges to line boxes with matchBoxes. Checks that every box lies inside
// its page and that every matched glyph's centre lies inside a box.
//
// usage: dart build cli -t tool/match_boxes_check.dart -o build/match_boxes_check
//        PDFIUM_PATH=build/match_boxes_check/bundle/lib/libpdfium_dart.dylib \
//          build/match_boxes_check/bundle/bin/match_boxes_check \
//          [--query Q]... FILE.pdf
//
// Prints one JSON object without page text. Exits 1 when a check fails.
import 'dart:convert';
import 'dart:io';

import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

// 'tion' mostly matches second halves of words split across a line, which
// only alt holds.
const _defaultQueries = ['magic', 'attack roll', 'character', 'damage', 'tion'];
const _hitsPerQuery = 25;
const _tolerance = 0.5;

final class _PdfrxSource implements PdfTextSource {
  _PdfrxSource(this.document);

  final PdfDocument document;

  @override
  int get pageCount => document.pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async =>
      (await document.pages[pageNumber - 1].loadText())?.fullText ?? '';
}

Future<void> main(List<String> args) async {
  final queries = <String>[];
  String? path;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--query' && i + 1 < args.length) {
      queries.add(args[++i]);
    } else if (path == null && !args[i].startsWith('--')) {
      path = args[i];
    } else {
      stderr.writeln('usage: match_boxes_check [--query Q]... FILE.pdf');
      exit(64);
    }
  }
  if (path == null) {
    stderr.writeln('usage: match_boxes_check [--query Q]... FILE.pdf');
    exit(64);
  }
  exit(await _check(path, queries.isEmpty ? _defaultQueries : queries) ? 0 : 1);
}

Future<bool> _check(String path, List<String> queries) async {
  await pdfrxInitialize();
  final document = await PdfDocument.openFile(path);
  final temp = Directory.systemTemp.createTempSync('match_boxes_check_');
  try {
    await PdfPageIndex.disk(temp.path)
        .index(_PdfrxSource(document), bookId: 'book')
        .drain<void>();
    final collection = DiskCollection.open(temp.path);
    final report = <Map<String, Object>>[];
    var ok = true;
    for (final q in queries) {
      final hits = collection.search(Query.parse(q), limit: _hitsPerQuery).hits;
      var textRanges = 0, altRanges = 0, boxes = 0, glyphs = 0;
      final failures = <String>[];
      for (final hit in hits) {
        final page = document.pages[hit.page - 1];
        final raw = await page.loadText();
        if (raw == null) {
          failures.add('page ${hit.page}: no text');
          continue;
        }
        final rects = [
          for (final r in raw.charRects)
            PageRect(r.left, r.top, r.right, r.bottom),
        ];
        final normalized = normalizePdfPageText(raw.fullText);
        final matches = matchBoxes(
          normalized,
          PageTextLines(raw.fullText, rects),
          hit.matches,
        );
        final all = [for (final m in matches) ...m];
        textRanges += hit.matches['text']?.length ?? 0;
        altRanges += hit.matches['alt']?.length ?? 0;
        boxes += all.length;
        if (all.isEmpty) failures.add('page ${hit.page}: no boxes');

        final swap = page.rotation.index.isOdd;
        final width = swap ? page.height : page.width;
        final height = swap ? page.width : page.height;
        for (final b in all) {
          if (b.left < -_tolerance ||
              b.bottom < -_tolerance ||
              b.right > width + _tolerance ||
              b.top > height + _tolerance) {
            failures.add('page ${hit.page}: box $b outside $width x $height');
          }
        }

        final rawRanges = [
          for (final r
              in hit.matches['text'] ?? const <({int start, int end})>[])
            normalized.rawRange(r.start, r.end),
          for (final r
              in hit.matches['alt'] ?? const <({int start, int end})>[])
            ...normalized.altRawRanges(r.start, r.end),
        ];
        for (final range in rawRanges) {
          if (range.end > rects.length) {
            failures.add(
              'page ${hit.page}: range ${range.start}-${range.end} past '
              '${rects.length} character boxes',
            );
          }
          for (var i = range.start; i < range.end && i < rects.length; i++) {
            final c = rects[i];
            if (raw.fullText.codeUnitAt(i) <= 0x20 ||
                c.left >= c.right ||
                c.top <= c.bottom) {
              continue;
            }
            glyphs++;
            final x = (c.left + c.right) / 2, y = (c.top + c.bottom) / 2;
            final inside = all.any(
              (b) =>
                  x >= b.left - _tolerance &&
                  x <= b.right + _tolerance &&
                  y >= b.bottom - _tolerance &&
                  y <= b.top + _tolerance,
            );
            if (!inside) {
              failures.add('page ${hit.page}: glyph $i at ($x, $y) unmarked');
            }
          }
        }
      }
      ok = ok && failures.isEmpty && hits.isNotEmpty;
      report.add({
        'query': q,
        'hitsChecked': hits.length,
        'pages': [for (final h in hits) h.page],
        'textRanges': textRanges,
        'altRanges': altRanges,
        'boxes': boxes,
        'glyphsChecked': glyphs,
        'failures': failures,
      });
    }
    stdout.writeln(
      jsonEncode({
        'pageCount': document.pages.length,
        'queries': report,
        'check': ok ? 'PASS' : 'FAIL',
      }),
    );
    return ok;
  } finally {
    await document.dispose();
    temp.deleteSync(recursive: true);
  }
}

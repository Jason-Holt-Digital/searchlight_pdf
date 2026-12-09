# Searchlight PDF

[![Pub Version](https://img.shields.io/pub/v/searchlight_pdf)](https://pub.dev/packages/searchlight_pdf)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Repository](https://img.shields.io/badge/repository-Jason--Holt--Digital%2Fsearchlight__pdf-24292f)](https://github.com/Jason-Holt-Digital/searchlight_pdf)
[![Publisher](https://img.shields.io/badge/publisher-jasonholtdigital.com-2b7cff)](https://pub.dev/publishers/jasonholtdigital.com)

`searchlight_pdf` is the pure-Dart PDF companion to [Searchlight](https://pub.dev/packages/searchlight).
It cleans PDF page text so full-text search matches what readers see on the page, hands the cleaned pages to Searchlight to index on disk or in memory, and maps search hits back to highlight rectangles in PDF page coordinates.

It works with any PDF engine that can extract page text, such as `pdfrx`, `pdfrx_engine` or `syncfusion_flutter_pdf`.
You pass each page's raw text in through `PdfTextSource`, so `searchlight_pdf` stays pure Dart with no native or Flutter dependency of its own.

## How the pieces fit

| Step | API | Platforms |
| --- | --- | --- |
| Read raw page text from your PDF engine | `PdfTextSource` | All Dart platforms (including web) |
| Clean PDF extraction quirks and track raw offsets | `normalizePdfPageText`, `NormalizedPageText` | All Dart platforms (including web) |
| Index books to disk in resumable 32-page batches | `PdfBookIndexer`, `PdfIndexProgress` | Native only (`dart:isolate`, `dart:io`, `dart:ffi`) |
| Stream page records for in-memory or custom indexes | `readPdfPages`, `PdfPageRecord` | All Dart platforms (including web) |
| Map search hits or raw ranges to page highlight boxes | `matchBoxes`, `PageTextLines`, `PageRect` | All Dart platforms (including web) |

Typical flow:

1. **Extract**: implement `PdfTextSource` over the PDF engine your app uses.
2. **Normalize and index**: feed that source to `PdfBookIndexer` (native disk search with `DiskCollection`) or `readPdfPages` (in-memory `Searchlight` or another index).
3. **Highlight**: when a reader opens a search hit, pass the page's raw text, character rectangles, and `hit.matches` to `matchBoxes` to get line boxes to paint over the PDF.

## Installation

Requires Dart `^3.11.4` and `searchlight` `^0.3.0`.

```bash
dart pub add searchlight searchlight_pdf

# or in a Flutter project
flutter pub add searchlight searchlight_pdf
```

## Quick start

This example implements `PdfTextSource` over in-memory page strings containing common PDFium extraction quirks, indexes them to disk with `PdfBookIndexer`, and searches them through Searchlight's `DiskCollection`:

```dart
import 'dart:io';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

final class ListTextSource implements PdfTextSource {
  ListTextSource(this.pages);

  final List<String> pages;

  @override
  int get pageCount => pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async => pages[pageNumber - 1];
}

Future<void> main() async {
  // Raw page text as PDFium returns it (U+0002 marks a hyphenated break).
  final source = ListTextSource([
    'C O M B A T\r\nRoll for initiative.',
    '', // Blank or scanned page; skipped by PdfBookIndexer.
    'The ele\u0002\r\nments of a grid\u0002based map.',
  ]);

  final dir = Directory.systemTemp.createTempSync('searchlight_pdf_');
  try {
    final indexer = PdfBookIndexer(dir.path);
    await for (final progress in indexer.index(source, bookId: 'rules')) {
      print(
        '${progress.pagesRead}/${progress.pageCount} read, '
        '${progress.searchablePages} searchable, '
        'complete=${progress.complete}',
      );
    }

    final collection = DiskCollection.open(dir.path);
    for (final term in ['combat', 'elements', 'grid-based']) {
      final result = collection.search(Query.parse(term));
      for (final hit in result.hits) {
        print('$term -> ${hit.group} p.${hit.page} ${hit.matches}');
      }
    }
  } finally {
    dir.deleteSync(recursive: true);
  }
}
```

Output:

```text
3/3 read, 2 searchable, complete=false
3/3 read, 2 searchable, complete=true
combat -> rules p.1 {text: [(end: 6, start: 0)]}
elements -> rules p.3 {text: [(end: 12, start: 4)]}
grid-based -> rules p.3 {alt: [(end: 14, start: 10), (end: 20, start: 15)]}
```

## Connecting your PDF engine (`PdfTextSource`)

`PdfTextSource` has two members:

- `pageCount`: total pages in the PDF.
- `loadPageText(int pageNumber)`: returns the raw text of 1-based `pageNumber` (`1` through `pageCount`), or `''` for a page without text.

Your app owns the source and closes or disposes the underlying PDF document.

With `pdfrx_engine` (in Flutter apps, import `package:pdfrx/pdfrx.dart` instead; `PdfDocument` exposes the same API):

```dart
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

final class PdfrxTextSource implements PdfTextSource {
  PdfrxTextSource(this.document);

  final PdfDocument document;

  @override
  int get pageCount => document.pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async =>
      (await document.pages[pageNumber - 1].loadText())?.fullText ?? '';
}
```

**Memory note for large PDFs:** PDFium keeps parsed fonts and images attached to an open `PdfDocument` until it is disposed, which can grow memory by hundreds of megabytes across a 500 to 1,000+ page book.
When indexing large files in a background job, reopen the document once per `PdfBookIndexer.batchSize` (32) pages inside `loadPageText` and dispose the previous handle when crossing a batch boundary.

## Text normalization and the `alt` field

PDF engines return text with layout artifacts that break word search.
`normalizePdfPageText(raw)` cleans the patterns found in real PDFs and returns a `NormalizedPageText` containing `text`, `alt`, and offset maps back to `raw`:

- **Hyphenated splits (`U+0002` and `U+00AD`)**: When PDFium's hyphen mark (`U+0002`) or a soft hyphen (`U+00AD`) appears between two letters (across optional whitespace or line breaks), the word is rejoined in `text` (`ele\u0002\r\nments` becomes `elements`; `grid\u0002based` becomes `gridbased`), and its separated parts are added to `alt` (`ele ments`; `grid based`). A word split twice (`non\u0002player\u0002character`) joins into `nonplayercharacter` and records every split step in `alt` (`non player nonplayer character`). Outside letter-to-letter pairs, `U+0002` becomes a single space (`me\u00028` becomes `me 8`) and `U+00AD` is dropped (`4\u00AD2` becomes `42`).
- **Letter-spaced headings**: Collapses runs of four or more single uppercase letters separated by single ASCII spaces (`C O M B A T` becomes `COMBAT`). Runs stop at line breaks, so headings on consecutive lines stay separate words. Shorter runs (`A B C`) are left alone.
- **Ligatures and apostrophes**: Expands `ﬀ`, `ﬁ`, `ﬂ`, `ﬃ`, `ﬄ`, `ﬅ`, and `ﬆ` (`U+FB00`–`U+FB06`) into ASCII letters, and converts `‘` (`U+2018`), `’` (`U+2019`), and `ʼ` (`U+02BC`) to `'`.
- **Whitespace and control characters**: Replaces line breaks, tabs, non-breaking and Unicode spaces, and control characters with single ASCII spaces and trims both ends. Whitespace-only pages normalize to empty `text` and empty `alt`.

Plain ASCII hyphens (`-`) are left as written; Searchlight's `Tokenizer` already indexes inline hyphenated words like `grid-based` as both `gridbased` and `grid` + `based`.

### Why `alt` exists

PDFium emits `U+0002` for both a word broken across a line (`ele-\nments`) and a real hyphenated compound that happened to wrap (`grid-\nbased`).
Without a dictionary, those two cases are indistinguishable.
Rejoining into `text` lets searches for `elements` succeed, while keeping `grid based` in `alt` lets searches for `grid`, `based`, and `grid-based` (which `Query.parse` treats as the phrase `"grid based"`) all match the same page.

### Mapping normalized ranges back to raw text

`NormalizedPageText` keeps UTF-16 offset maps back to the original raw string so matches can be tied to character boxes:

- `rawRange(start, end)` maps a UTF-16 range `[start, end)` in `text` back to `({int start, int end})` in `raw`. Throws `RangeError` if out of bounds.
- `altRawRanges(start, end)` maps a UTF-16 range `[start, end)` in `alt` to `List<({int start, int end})>`, one range per split word touched, in page order. Each range spans the whole split word (both halves and the line break between them), even if the `alt` range covers only one half. Throws `RangeError` if out of bounds.

```dart
import 'package:searchlight_pdf/searchlight_pdf.dart';

void main() {
  const raw = 'C O M B A T\r\nThe ele\u0002\r\nments of a grid\u0002based map.';
  final page = normalizePdfPageText(raw);

  print(page.text); // COMBAT The elements of a gridbased map.
  print(page.alt); // ele ments grid based

  final at = page.text.indexOf('elements');
  final rawTextRange = page.rawRange(at, at + 'elements'.length);
  print(rawTextRange); // (end: 28, start: 17) -> 'ele\u0002\r\nments'

  final altAt = page.alt.indexOf('based');
  for (final range in page.altRawRanges(altAt, altAt + 'based'.length)) {
    print(range); // (end: 44, start: 34) -> 'grid\u0002based'
  }
}
```

## Indexing large books to disk (`PdfBookIndexer`)

For libraries of books or manuals on native platforms, `PdfBookIndexer` writes each book into a Searchlight `DiskCollection` as one group (`bookId`) with `'text'` and `'alt'` fields:

- **32-page batches on a worker isolate**: `index(source, bookId: ...)` reads batches of `PdfBookIndexer.batchSize` (32) pages from `source` on the calling isolate, then normalizes, analyzes, and writes each batch segment on a short-lived worker isolate. Calling `source.loadPageText` on the caller's isolate works with PDF engines bound to the UI isolate or platform channels, while moving CPU work and blocking file I/O off the caller.
- **Searchable as it goes**: Every committed batch is searchable right away once a `DiskCollection` reader calls `refresh()`.
- **Blank and scanned pages are skipped**: Pages whose normalized `text` is empty are not indexed. `PdfIndexProgress.pagesRead` counts all pages read; `searchablePages` counts only pages with text.
- **Progress events**: Emits one `PdfIndexProgress(complete: false)` after each batch commits, then one final event with `complete: true` after the batches are merged into one segment via `finishGroup`. An already-complete book emits one `complete: true` event immediately without calling `source.loadPageText`.
- **Crash-safe and resumable**: Cancelling the stream subscription stops after the current batch commits. If the subscription is cancelled, `source.loadPageText` throws, or the process exits, calling `index` again with the same `bookId` skips committed batches and merges to the same final index.

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

Future<void> indexBook({
  required String indexDirectory,
  required PdfTextSource source,
  required String bookId,
  required bool pdfChanged,
}) async {
  // Run DiskCollection reads and writes off the Flutter UI isolate in apps.
  final collection = DiskCollection.open(indexDirectory);
  if (collection.needsRebuild) {
    // Format or analyzer changed; every group reads as empty and will rebuild.
  } else if (pdfChanged) {
    // PdfBookIndexer skips an already-complete bookId until you remove it.
    collection.removeGroup(bookId);
  }

  final indexer = PdfBookIndexer(indexDirectory);
  await for (final progress in indexer.index(source, bookId: bookId)) {
    collection.refresh();
    final hits = collection.search(Query.parse('magic'));
    print(
      'Read ${progress.pagesRead}/${progress.pageCount} '
      '(${progress.searchablePages} searchable, ${hits.total} hits so far)',
    );
  }
}
```

Operational rules to keep in mind:

- **Changed PDFs**: `PdfBookIndexer` leaves a complete `bookId` untouched. Track file fingerprints (such as size, modified time, or SHA-256) in your app and call `collection.removeGroup(bookId)` before re-indexing a replaced PDF.
- **Rebuilds (`DiskCollection.needsRebuild`)**: When the on-disk format or analyzer changes, `DiskCollection` opens empty with `needsRebuild == true`; a damaged or missing segment file found during a read or write also sets `needsRebuild`. The first write starts fresh and sweeps old files; check `needsRebuild` to clear any app-side "already indexed" state so every book gets re-indexed.
- **Custom `Tokenizer`**: If you pass `tokenizer:` to `PdfBookIndexer`, open `DiskCollection` and call `Query.parse` with the same `Tokenizer`. Because `tokenizer` is sent to the worker isolate, any custom `stemmer` function inside it must be sendable to another isolate: a top-level or static function, or a closure that captures only sendable values.
- **Errors**: Exceptions thrown by `source.loadPageText` propagate to the stream with earlier batches preserved on disk. An uncaught error in the worker isolate arrives as `RemoteError`; an unexpected worker exit arrives as `StateError`.
- **Searching in Flutter apps**: `PdfBookIndexer` offloads writes automatically, while `DiskCollection.open`, `refresh`, `search`, and `pageText` perform synchronous file I/O. Keep a long-lived worker isolate for `DiskCollection` reads so the UI never blocks and segment dictionaries stay warm.
- **One run per `bookId`**: Run at most one `index` stream per `bookId` at a time; concurrent runs on the same `bookId` can race: once one run finishes the group, the other's next batch write fails, and its stream gets a `RemoteError` wrapping searchlight's `StateError`. Indexing different books safely serializes writes through `DiskCollection`'s file lock.

## In-memory indexing, web support, and other indexes

### Streaming page records (`readPdfPages` and `PdfPageRecord`)

When you are indexing into an in-memory `Searchlight` database (or another store such as SQLite FTS5), `readPdfPages` streams one `PdfPageRecord` at a time so an entire book never sits in memory at once.
Cancelling the stream stops reading, and `fromPage` (1-based) resumes from a given page.

Each `PdfPageRecord` carries:

- `documentId`: document identifier
- `page`: 1-based page number
- `text`: `NormalizedPageText` (access strings through `record.text.text` and `record.text.alt`)
- `id`: `'$documentId#$page'`
- `toSearchlightRecord()`: map matching `PdfPageRecord.schema`

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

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
    'Chapter one',
    '',
    'The ele\u0002\r\nments of a grid\u0002based map.',
  ]);

  final db = Searchlight.create(
    stemming: true,
    useDefaultStopWords: true,
    schema: PdfPageRecord.schema,
  );

  await for (final record in readPdfPages(source, documentId: 'rules')) {
    if (record.text.text.isEmpty) continue;
    db.insert(record.toSearchlightRecord());
  }

  final result = db.search(
    query: Query.parse('grid-based'),
    properties: const ['text', 'alt'],
  );

  for (final hit in result.hits) {
    print('${hit.id}: ${hit.matches}');
    // rules#3: {alt: [(end: 14, start: 10), (end: 20, start: 15)]}
  }

  await db.dispose();
}
```

Three details to watch when using `PdfPageRecord.schema` with `Searchlight`:

1. **Pass `properties: const ['text', 'alt']`**: `PdfPageRecord.schema` declares `documentId` as `SchemaType.string`. Omitting `properties` causes `Searchlight.search` to search `documentId` as well.
2. **Align tokenizer defaults**: `Searchlight.create` defaults to `stemming: false` and no stop words, while `Query.parse` and `DiskCollection` default to English with stemming and stop words enabled. Pass `stemming: true, useDefaultStopWords: true` to `Searchlight.create` if you want identical matching.
3. **Skip empty pages if unwanted**: Unlike `PdfBookIndexer`, `readPdfPages` yields a record for every page, including blank or scanned pages where `record.text.text.isEmpty`.

To use another search backend such as SQLite FTS5, store `record.text.text` and `record.text.alt` in two columns.

### Web support with Searchlight's `SearchIndex`

`PdfBookIndexer` and `DiskCollection` are native-only.
If your app uses Searchlight's multi-source `SearchIndex` with `Retriever.pages` on native platforms and wants the same context ranking and filters on the web, build an in-memory `Searchlight` database with `kind` and `bookId` declared as `SchemaType.enumType` (rather than `PdfPageRecord.schema`, which uses `documentId` as `SchemaType.string`):

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

Future<SearchIndex> buildWebPageIndex(
  Map<String, PdfTextSource> sources,
) async {
  final db = Searchlight.create(
    stemming: true,
    useDefaultStopWords: true,
    schema: Schema({
      'kind': const TypedField(SchemaType.enumType),
      'bookId': const TypedField(SchemaType.enumType),
      'page': const TypedField(SchemaType.number),
      'text': const TypedField(SchemaType.string),
      'alt': const TypedField(SchemaType.string),
    }),
  );

  for (final MapEntry(key: bookId, value: source) in sources.entries) {
    await for (final record in readPdfPages(source, documentId: bookId)) {
      if (record.text.text.isEmpty) continue;
      db.insert({
        'id': 'page:$bookId:${record.page}',
        'kind': 'page',
        'bookId': bookId,
        'page': record.page,
        'text': record.text.text,
        'alt': record.text.alt,
      });
    }
  }

  return SearchIndex([Retriever.records(db)]);
}
```

## Highlighting matches on the PDF page (`matchBoxes` and `PageTextLines`)

Searchlight hits (`DiskHit`, `SearchHit`, `SearchIndexHit`) return `hit.matches` as `Map<String, List<({int start, int end})>>`, holding UTF-16 ranges into the indexed `text` and `alt` fields.
`matchBoxes` turns those ranges into highlight rectangles on the page:

- **`PageRect(left, top, right, bottom)`**: Rectangle in **unrotated PDF page coordinates** (origin at the bottom left, y up so `top >= bottom`, unit in points, matching PDFium and `pdfrx`'s `PdfRect`).
- **`PageTextLines(rawText, charRects)`**: Groups the page's raw text and character boxes (index for index) into lines. Handles wrapped lines without explicit `\r`/`\n`, multi-column layouts, and sideways text such as rotated tables.
- **`matchBoxes(page, lines, matches)`**: Reads `'text'` and `'alt'` ranges (ignoring other fields) and returns `List<List<PageRect>>`: one inner list per match in page order, with one box per line the match spans, stretched across the full thickness of that line.

How `matchBoxes` handles tricky cases:

- **Split words**: A match on a hyphen-split word (in `'text'` or on either half in `'alt'`) marks both halves across their lines. An `'alt'` match spanning two split words produces one list per word and marks nothing between them.
- **Overlaps**: A match contained inside an earlier match (such as an `'alt'` half inside a `'text'` match) is dropped; a partial overlap is marked only past the earlier match.
- **Stale indexes**: Ranges that fall outside `page.text` or `page.alt` (for instance, if the PDF changed after indexing) are skipped instead of throwing `RangeError`.
- **Rotated pages (`/Rotate`)**: Boxes stay in unrotated PDF page coordinates, just as PDFium reports `charRects`, so your viewer turns them with the page when painting (for example, `pdfrx`'s `PdfRect.toRectInDocument(page: pdfPage, pageRect: pageRect)`).

```dart
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

Future<List<List<PdfRect>>> highlightBoxesForPage(
  PdfPage pdfPage,
  Map<String, List<({int start, int end})>> matches,
) async {
  final raw = await pdfPage.loadText();
  if (raw == null) return const [];

  final page = normalizePdfPageText(raw.fullText);
  final lines = PageTextLines(raw.fullText, [
    for (final r in raw.charRects) PageRect(r.left, r.top, r.right, r.bottom),
  ]);

  return [
    for (final match in matchBoxes(page, lines, matches))
      [
        for (final box in match)
          PdfRect(box.left, box.top, box.right, box.bottom),
      ],
  ];
}
```

Grouping boxes per match (`List<List<PageRect>>`) lets your viewer outline or scroll to a single match (such as the first inner list), or flatten the lists when painting every match on the page.

### Saved highlights and result snippets

- **Raw-text ranges outside search**: Call `PageTextLines.boxes(start, end)` directly with raw-text UTF-16 offsets to compute the same full-line boxes for saved user highlights or annotations.
- **Snippets for `alt`-only hits**: When a query matches only through `alt` (for example, `grid-based` or `based` on a page with `grid\u0002based`), `hit.matches` has an `'alt'` entry and no `'text'` entry. When rendering search-result excerpts from `collection.pageText(bookId, page)`, check `'text'` first and fall back to `'alt'`, keeping in mind that `alt` holds only the page's split-word halves rather than full sentences.

## Platform support, known limits, and non-goals

### Platform support

| Feature | Mobile, Desktop, Dart VM | Web (`dart2js` / `dart2wasm`) |
| --- | --- | --- |
| `PdfTextSource` | Supported | Supported |
| `normalizePdfPageText`, `NormalizedPageText` | Supported | Supported |
| `readPdfPages`, `PdfPageRecord` | Supported | Supported |
| `matchBoxes`, `PageTextLines`, `PageRect` | Supported | Supported |
| `PdfBookIndexer`, `PdfIndexProgress` | Supported | Compiles; the stream from `index()` fails with `UnsupportedError` (no `Isolate.spawn` on the web) |

Web apps import the same `package:searchlight_pdf/searchlight_pdf.dart`. It compiles with dart2js and dart2wasm; only `PdfBookIndexer.index` and searchlight's `DiskCollection` fail at runtime.

### Known limits

- **Rotated pages (`/Rotate`) and line-break hyphens**: On pages with `/Rotate`, PDFium drops the end-of-line hyphen (`U+0002`), so words split across lines there are not rejoined ([#4](https://github.com/Jason-Holt-Digital/searchlight_pdf/issues/4)). `matchBoxes` itself works on rotated pages using unrotated page coordinates.
- **Plain ASCII line-break hyphens**: Only PDFium's `U+0002` hyphen mark and Unicode soft hyphens (`U+00AD`) trigger word rejoining. Engines that emit a literal ASCII `-` before a newline are not rejoined.
- **Letter-spaced collapsing**: Only runs of four or more single uppercase letters separated by single ASCII spaces are collapsed (`C O M B A T` becomes `COMBAT`). Shorter runs and lowercase letter-spaced text stay separated.

### Not included

- **PDF parsing or text extraction**: supply your own engine behind `PdfTextSource`.
- **OCR**: scanned or image-only PDFs produce no text; `PdfBookIndexer` skips those pages.
- **Rendering or viewer widgets**: painting highlight boxes belongs to your app.
- **Indexing scheduler or staleness tracking**: deciding which books to index, when to pause, and when to remove or rebuild a group belongs to your app.

## Verification tools and real-world usage

This repository includes two CLI tools (built against `pdfrx_engine`) for checking indexing and highlight geometry on your own PDFs:

- `tool/index_pdf.dart` indexes a PDF with `PdfBookIndexer` while searching the collection concurrently and reports peak RSS without PDFium (on Linux use `.so` instead of `.dylib`):

```sh
dart build cli -t tool/index_pdf.dart -o build/index_pdf
PDFIUM_PATH=$PWD/build/index_pdf/bundle/lib/libpdfium_dart.dylib \
  build/index_pdf/bundle/bin/index_pdf --query magic book.pdf
```

- `tool/match_boxes_check.dart` indexes a PDF, runs queries, and checks that every box from `matchBoxes` lies inside its page and covers every matched glyph:

```sh
dart build cli -t tool/match_boxes_check.dart -o build/match_boxes_check
PDFIUM_PATH=$PWD/build/match_boxes_check/bundle/lib/libpdfium_dart.dylib \
  build/match_boxes_check/bundle/bin/match_boxes_check book.pdf
```

For a complete Flutter app that indexes two PDF rulebooks (~560 pages) on macOS with `PdfBookIndexer` and on the web in memory, searches them through `SearchIndex`, and paints `matchBoxes` highlights with `pdfrx`, see [Searchlight's Flutter example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example).

## Background

- [Package scope](https://github.com/Jason-Holt-Digital/searchlight_pdf/blob/main/docs/research/package-spec.md)
- [Library evaluation](https://github.com/Jason-Holt-Digital/searchlight_pdf/blob/main/docs/research/library-evaluation.md): why extraction stays outside the package
- [Current understanding](https://github.com/Jason-Holt-Digital/searchlight_pdf/blob/main/docs/research/current-understanding.md)

## License

Apache License 2.0. See [LICENSE](LICENSE).

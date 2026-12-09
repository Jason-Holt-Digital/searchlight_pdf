# Searchlight PDF

[![Pub Version](https://img.shields.io/pub/v/searchlight_pdf)](https://pub.dev/packages/searchlight_pdf)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Repository](https://img.shields.io/badge/repository-Jason--Holt--Digital%2Fsearchlight__pdf-24292f)](https://github.com/Jason-Holt-Digital/searchlight_pdf)
[![Publisher](https://img.shields.io/badge/publisher-jasonholtdigital.com-2b7cff)](https://pub.dev/publishers/jasonholtdigital.com)

`searchlight_pdf` is the pure-Dart PDF companion to [Searchlight](https://pub.dev/packages/searchlight).
It cleans extracted PDF page text (rejoining hyphen-split words, collapsing letter-spaced headings, and expanding ligatures), hands the cleaned pages to Searchlight to index on disk or in memory, and maps search hits back to highlight rectangles in PDF page coordinates.

It has no Flutter or native PDF dependency of its own.
Supply raw page text from whatever PDF engine you use (such as `pdfrx`, `pdfrx_engine`, or `syncfusion_flutter_pdf`) by implementing `PdfTextSource`.

## Overview

| Task | API | Platforms |
| --- | --- | --- |
| Supply raw page text | `PdfTextSource` | All Dart platforms (including web) |
| Clean page text and map ranges back to raw offsets | `normalizePdfPageText`, `NormalizedPageText` | All Dart platforms (including web) |
| Index books to disk in resumable 32-page batches | `PdfBookIndexer`, `PdfIndexProgress` | Native only (`dart:isolate`, `dart:io`, `dart:ffi`) |
| Stream page records for in-memory or custom indexes | `readPdfPages`, `PdfPageRecord` | All Dart platforms (including web) |
| Map hit ranges or raw offsets to page highlight boxes | `matchBoxes`, `PageTextLines`, `PageRect` | All Dart platforms (including web) |

Typical pipeline: implement `PdfTextSource`, feed it to `PdfBookIndexer` (native disk index) or `readPdfPages` (in-memory, web, or custom index), and pass `hit.matches` with the page's character rectangles to `matchBoxes` when highlighting results.

All platforms import `package:searchlight_pdf/searchlight_pdf.dart`.
The package compiles with `dart2js` and `dart2wasm`; on the web, listening to the stream from `PdfBookIndexer.index()` fails with `UnsupportedError` (as does Searchlight's `DiskCollection.open`).

## Installation

Requires Dart `^3.11.4` and `searchlight` `^0.3.0`.

```bash
dart pub add searchlight searchlight_pdf

# or in a Flutter project
flutter pub add searchlight searchlight_pdf
```

## Quick start

Implement `PdfTextSource`, index pages to disk with `PdfBookIndexer`, and search them through Searchlight's `DiskCollection`:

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

## Providing page text (`PdfTextSource`)

`PdfTextSource` has two members:

- `int get pageCount`: total pages in the PDF.
- `Future<String> loadPageText(int pageNumber)`: returns the raw text of 1-based `pageNumber` (`1` through `pageCount`), or `''` for a page without text.

`PdfBookIndexer` and `readPdfPages` call `loadPageText` one page at a time in ascending page order (skipping committed batches on resume) and never close or dispose the source. If Searchlight drops a damaged batch during a run, `PdfBookIndexer` makes another pass that reads that batch's pages again, so a source must be able to return any page more than once.
Close or dispose the underlying PDF document yourself when you are done.

Example with `pdfrx_engine` (in Flutter apps, import `package:pdfrx/pdfrx.dart` instead; `PdfDocument` exposes the same API):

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

**Memory watch-out with PDFium (`pdfrx` / `pdfrx_engine`):** An open `PdfDocument` retains parsed fonts and images until disposed, which can grow memory by hundreds of megabytes across a 500+ page book.
To cap memory while indexing, dispose and reopen the `PdfDocument` inside `loadPageText` every `PdfBookIndexer.batchSize` (32) pages.

## Text normalization (`normalizePdfPageText`)

`normalizePdfPageText(String raw)` returns a `NormalizedPageText` containing two searchable strings (`text` and `alt`) plus UTF-16 offset maps back to `raw`:

- **Hyphenated splits (`U+0002` and `U+00AD`)**: Between two letters (across optional whitespace or line breaks), PDFium's hyphen mark (`U+0002`) and soft hyphens (`U+00AD`) rejoin the word in `text` (`ele\u0002\r\nments` becomes `elements`; `grid\u0002based` becomes `gridbased`) and append its separated parts to `alt` (`ele ments`; `grid based`). A word split twice (`non\u0002player\u0002character`) joins into `nonplayercharacter` in `text` and records every split step in `alt` (`non player nonplayer character`). Outside letter-to-letter pairs, `U+0002` becomes a single space (`me\u00028` becomes `me 8`) and `U+00AD` is dropped (`4\u00AD2` becomes `42`).
- **Letter-spaced capitals**: Collapses runs of 4 or more single uppercase letters separated by single raw ASCII spaces (`C O M B A T` becomes `COMBAT`). Runs stop at line breaks, so headings on consecutive lines stay separate words. Shorter runs (`A B C`) and lowercase runs stay separated.
- **Ligatures and apostrophes**: Expands `ﬀ`, `ﬁ`, `ﬂ`, `ﬃ`, `ﬄ`, `ﬅ`, and `ﬆ` (`U+FB00`–`U+FB06`) into ASCII letters, and converts `‘` (`U+2018`), `’` (`U+2019`), and `ʼ` (`U+02BC`) to `'`.
- **Whitespace and control characters**: Collapses line breaks, tabs, Unicode and non-breaking spaces, and control characters into single ASCII spaces and trims both ends. Whitespace-only pages produce empty `text` and empty `alt`.

Plain ASCII hyphens (`-`) are left as written: Searchlight's `Tokenizer` indexes inline `grid-based` as both `gridbased` and `grid` + `based`, while literal `-` characters before a newline are not rejoined.

**Index and search both `text` and `alt`.**
Rejoined words (`elements`) match `text`, while separated halves of wrapped compounds (`grid`, `based`, and `grid-based`, which `Query.parse` parses as the phrase `"grid based"`) match `alt`.
`PdfBookIndexer` indexes both fields automatically; when using `Searchlight` or another backend such as SQLite FTS5, store and query both.

**Snippets for `alt`-only hits:** When a query matches only `alt`, `hit.matches` has an `'alt'` entry and no `'text'` entry.
When rendering excerpts from `collection.pageText(bookId, page)`, check `'text'` first; if you fall back to `'alt'`, keep in mind that `alt` holds only space-separated split-word parts rather than full sentences.

### Mapping normalized ranges back to raw text

`NormalizedPageText` maps UTF-16 ranges in `text` or `alt` back to UTF-16 ranges in `raw`:

- `rawRange(int start, int end)` returns `({int start, int end})` in `raw` for `[start, end)` in `text` (an empty range `start == end` returns a zero-length raw range). Throws `RangeError` if out of bounds.
- `altRawRanges(int start, int end)` returns `List<({int start, int end})>`, one range per split word touched, in page order. Each range spans the whole split word (both halves and the break between them), even if `[start, end)` covers only one half. Throws `RangeError` if out of bounds.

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

## Disk indexing (`PdfBookIndexer`)

`PdfBookIndexer(String directory, {Tokenizer? tokenizer})` writes a book into a Searchlight `DiskCollection` as one group (`bookId`) with `'text'` and `'alt'` fields.
When `tokenizer` is `null` (the default), it uses `DiskCollection`'s default analyzer (English with stemming and default stop words).
Native platforms only.

- **Batched worker writes**: `index(source, bookId: ...)` calls `source.loadPageText` on the calling isolate in batches of `PdfBookIndexer.batchSize` (32) pages (so UI-isolate and platform-channel PDF engines work directly), then normalizes, analyzes, and writes each batch segment on a short-lived worker isolate.
- **Live search**: Every committed batch becomes searchable as soon as a `DiskCollection` reader calls `refresh()`.
- **Blank pages skipped**: Pages whose normalized `text` is empty are not indexed. `PdfIndexProgress.pagesRead` counts all pages read; `searchablePages` counts only pages with text.
- **Progress events**: Emits one `PdfIndexProgress` event with `complete == false` after each newly committed batch, then one with `complete == true` after `finishGroup(bookId)` merges the batches into one segment. An already-complete `bookId` emits one `complete == true` event immediately without calling `source.loadPageText`.
- **Resumable and crash-safe**: Cancelling the subscription stops after the current batch commits. Calling `index` again with the same `bookId` after cancellation, a source error, or a process crash skips committed batches and merges to the same final index. If a batch write finds an earlier batch's segment missing or damaged, Searchlight drops that batch; `index` writes it again before finishing (up to 3 passes, then the stream fails with `StateError`).

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

Future<void> indexBook({
  required String indexDirectory,
  required PdfTextSource source,
  required String bookId,
  required bool pdfChanged,
}) async {
  // Run DiskCollection reads and writes off the Flutter UI isolate.
  final collection = DiskCollection.open(indexDirectory);
  if (collection.needsRebuild) {
    // Clear any app-side "indexed" flags and re-index any book that is
    // missing or incomplete in collection.groups.
  }
  if (pdfChanged) {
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

Watch out for:

- **Replaced PDFs**: `PdfBookIndexer` leaves a complete `bookId` untouched. Track file fingerprints (size, modified time, or SHA-256) in your app and call `collection.removeGroup(bookId)` before re-indexing a changed PDF.
- **Rebuilds (`DiskCollection.needsRebuild`)**: When `collection.needsRebuild` is `true` (after a format or analyzer change, or a missing or damaged segment file), ignore app-side "already indexed" state and re-index every book that is missing or has `complete == false` in `collection.groups`.
- **Custom `Tokenizer`**: Pass the same `Tokenizer` to `PdfBookIndexer`, `DiskCollection.open`, and `Query.parse`. Because `tokenizer` is sent to the worker isolate, any custom `stemmer` function must be isolate-sendable (top-level, static, or a closure capturing only sendable values).
- **Stream errors**: Exceptions from `source.loadPageText` propagate to the stream while earlier batches stay committed on disk. An uncaught worker isolate error arrives as `RemoteError`; an unexpected worker exit arrives as `StateError`.
- **One run per `bookId`**: Run at most one `index` stream per `bookId` at a time. Concurrent runs on the same `bookId` can race; once one finishes the group, the other's next batch write fails with a `RemoteError` wrapping Searchlight's `StateError`. Concurrent runs on different `bookId`s are safe (`DiskCollection` serializes writes with a file lock).
- **UI-isolate reads**: `PdfBookIndexer` offloads writes, while `DiskCollection.open`, `refresh`, `search`, and `pageText` perform synchronous file I/O. Keep a long-lived worker isolate for `DiskCollection` reads in Flutter apps so the UI never blocks and segment dictionaries stay warm.

## Streaming, in-memory, and web indexing (`readPdfPages`)

`readPdfPages(PdfTextSource source, {required String documentId, int fromPage = 1})` streams one `PdfPageRecord` at a time, holding only the current page in memory.
It runs on all Dart platforms (including web); use it to feed an in-memory `Searchlight` database or an external index such as SQLite FTS5.
Cancelling the subscription stops reading; pass 1-based `fromPage` to resume from a specific page.

Each `PdfPageRecord` exposes:

- `documentId`: `String` document identifier.
- `page`: 1-based `int` page number.
- `text`: `NormalizedPageText` (access strings via `record.text.text` and `record.text.alt`).
- `id`: `'$documentId#$page'`.
- `toSearchlightRecord()`: returns a `Map<String, Object?>` with `'id'`, `'documentId'`, `'page'`, `'text'`, and `'alt'`, matching `PdfPageRecord.schema` (`documentId: string`, `page: number`, `text: string`, `alt: string`).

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

Watch out for:

- **Pass `properties: const ['text', 'alt']`**: `PdfPageRecord.schema` declares `documentId` as `SchemaType.string`. Omitting `properties` causes `Searchlight.search` to search `documentId` as well.
- **Align tokenizer defaults**: `Searchlight.create` defaults to `stemming: false` and no stop words, while `Query.parse` and `DiskCollection` default to English with stemming and default stop words enabled. Pass `stemming: true, useDefaultStopWords: true` to `Searchlight.create` for matching behavior.
- **Skip empty pages yourself**: Unlike `PdfBookIndexer`, `readPdfPages` yields a record for every page, including blank or scanned pages where `record.text.text.isEmpty`.

For another search backend such as SQLite FTS5, store `record.text.text` and `record.text.alt` in two indexed columns.

### Web support with `SearchIndex`

On the web, `PdfBookIndexer` and `DiskCollection` are unavailable (`UnsupportedError`).
To get the same context-tier ranking and filters as native `Retriever.pages` in Searchlight's `SearchIndex`, feed `readPdfPages` into an in-memory `Searchlight` database with `kind` and `bookId` declared as `SchemaType.enumType` (not `PdfPageRecord.schema`, which declares `documentId` as `SchemaType.string`) and wrap it in `Retriever.records`:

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

## Highlighting matches (`matchBoxes` and `PageTextLines`)

Searchlight hits (`DiskHit`, `SearchHit`, `SearchIndexHit`) expose `hit.matches` as `Map<String, List<({int start, int end})>>` of UTF-16 ranges into the indexed `'text'` and `'alt'` fields.
`matchBoxes` converts those ranges into page highlight rectangles:

- **`PageRect(double left, double top, double right, double bottom)`**: Rectangle in **unrotated PDF page coordinates** (origin at bottom-left, y pointing up so `top >= bottom`, unit in points, matching PDFium and `pdfrx`'s `PdfRect`). Note the argument order: `(left, top, right, bottom)`.
- **`PageTextLines(String rawText, List<PageRect> charRects)`**: Pairs `rawText` code units and `charRects` 1:1 (up to the shorter length) and groups them into lines across explicit `\r`/`\n`, wrapped lines without line breaks, multi-column layouts, and sideways text such as rotated tables. Call `lines.boxes(int start, int end)` directly with raw-text UTF-16 offsets (clamped if out of bounds) to compute full-line boxes for saved highlights or annotations outside search.
- **`matchBoxes(NormalizedPageText page, PageTextLines lines, Map<String, List<({int start, int end})>> matches)`**: Reads `'text'` and `'alt'` ranges (ignoring other keys) and returns `List<List<PageRect>>` in page order: one inner list per match, with one box per spanned line stretched across that line's full thickness.

Edge cases:

- **Split words**: A match on a hyphen-split word (in `'text'` or on either half in `'alt'`) marks both halves across their lines. An `'alt'` match spanning two split words produces one inner list per word and marks nothing between them.
- **Overlaps**: A match contained inside an earlier match (such as an `'alt'` half inside a `'text'` match) is dropped; a partial overlap is marked only past the earlier match.
- **Stale indexes**: Ranges outside `page.text` or `page.alt` (for example, if the PDF changed after indexing) are skipped instead of throwing `RangeError`.
- **Rotated pages (`/Rotate`)**: Boxes stay in unrotated PDF page coordinates (matching PDFium's `charRects`), so transform them with the page when painting (for example, `pdfrx`'s `PdfRect.toRectInDocument(page: pdfPage, pageRect: pageRect)`).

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

Each inner list represents one match in page order (so you can scroll to the first match or outline the active one); flatten the outer list to paint every match on the page.

## Known limits and scope

### Known limits

- **Rotated pages (`/Rotate`) and line-break hyphens**: On pages with `/Rotate`, PDFium drops the end-of-line `U+0002` hyphen mark, so words split across lines there are not rejoined ([#4](https://github.com/Jason-Holt-Digital/searchlight_pdf/issues/4)). `matchBoxes` still works on rotated pages using unrotated page coordinates.
- **Caseless scripts**: Rejoining across `U+0002` and `U+00AD` needs letters with upper and lower case (Latin, Greek, Cyrillic, Armenian, and similar). In Hebrew, Arabic, CJK, and other caseless scripts the word is not rejoined: `U+0002` becomes a space and a line break stays a space, so the halves are separate words (`שלו\u0002\r\nם` becomes `שלו ם`); a soft hyphen (`U+00AD`) with no whitespace around it is simply removed (`שלו\u00ADם` becomes `שלום`).
- **Plain ASCII line-break hyphens**: Only `U+0002` and `U+00AD` trigger word rejoining; engines emitting a literal ASCII `-` before a newline are not rejoined.
- **Letter-spaced collapsing**: Only runs of 4 or more single uppercase letters separated by single ASCII spaces collapse; shorter runs and lowercase letter-spaced text stay separated.

### Out of scope

- **PDF parsing and text extraction**: supplied by your PDF engine behind `PdfTextSource`.
- **OCR**: scanned or image-only PDFs yield no text (`PdfBookIndexer` skips empty pages).
- **PDF rendering and highlight painting**: handled by your viewer.
- **Indexing scheduler and staleness tracking**: your app decides which books to index, when to pause, and when to remove or rebuild a group.

### Full example app

See [Searchlight's Flutter example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example) for an end-to-end Flutter integration using `PdfBookIndexer` on macOS, `readPdfPages` on the web, `SearchIndex`, and `matchBoxes` with `pdfrx`.

## License

Apache License 2.0. See [LICENSE](LICENSE).

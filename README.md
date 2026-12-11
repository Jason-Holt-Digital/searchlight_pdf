# Searchlight PDF

[![Pub Version](https://img.shields.io/pub/v/searchlight_pdf)](https://pub.dev/packages/searchlight_pdf)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Repository](https://img.shields.io/badge/repository-Jason--Holt--Digital%2Fsearchlight__pdf-24292f)](https://github.com/Jason-Holt-Digital/searchlight_pdf)
[![Publisher](https://img.shields.io/badge/publisher-jasonholtdigital.com-2b7cff)](https://pub.dev/publishers/jasonholtdigital.com)

`searchlight_pdf` is the pure-Dart PDF companion to [Searchlight](https://pub.dev/packages/searchlight).
It normalizes extracted PDF page text (rejoining hyphen-split words, collapsing letter-spaced headings, and expanding ligatures), indexes and searches books on disk or in memory through `PdfPageIndex`, and maps hit ranges back to highlight rectangles in PDF page coordinates.

The package has no Flutter or native PDF dependency.
Supply raw page text from your PDF engine (such as `pdfrx`, `pdfrx_engine`, or `syncfusion_flutter_pdf`) by implementing `PdfTextSource`.

## Overview

| Task | API | Platforms |
| --- | --- | --- |
| Supply raw page text | `PdfTextSource` | All Dart platforms (including web) |
| Clean page text and map ranges back to raw offsets | `normalizePdfPageText`, `NormalizedPageText` | All Dart platforms (including web) |
| Index and search books on disk in resumable 32-page batches | `PdfPageIndex.disk`, `PdfIndexProgress` | Native only (`dart:isolate`, `dart:io`, `dart:ffi`) |
| Index and search books in memory | `PdfPageIndex.memory`, `PdfIndexProgress` | All Dart platforms (including web) |
| Map hit ranges or raw offsets to page highlight boxes | `matchBoxes`, `PageTextLines`, `PageRect` | All Dart platforms (including web) |

Implement `PdfTextSource`, index books into `PdfPageIndex.disk` or `PdfPageIndex.memory`, and pass `pages.retriever` to Searchlight's `SearchIndex`.
Pass `hit.matches` and the page's character rectangles to `matchBoxes` when painting highlights.

All platforms import `package:searchlight_pdf/searchlight_pdf.dart`.
The library imports `dart:isolate` only on platforms with `dart:io`, so it compiles with `dart2js` and `dart2wasm`.
Calling `PdfPageIndex.disk` on the web throws `UnsupportedError`.

## Installation

Requires Dart `^3.14.0` and `searchlight` `^0.4.2`. Add both packages to `pubspec.yaml`.

```yaml
dependencies:
  searchlight: ^0.4.2
  searchlight_pdf: ^0.2.0
```

Or add them from the command line.

```bash
dart pub add searchlight searchlight_pdf

# or in a Flutter project
flutter pub add searchlight searchlight_pdf
```

## Quick start

Implement `PdfTextSource`, index pages with `PdfPageIndex`, and search them through Searchlight's `SearchIndex`.
Replace `PdfPageIndex.memory()` with `PdfPageIndex.disk(directory)` on native platforms to persist the index on disk.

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
  // Raw page text as PDFium returns it (U+0002 marks a hyphenated break).
  final source = ListTextSource([
    'C O M B A T\r\nRoll for initiative.',
    '', // Blank or scanned page; skipped by PdfPageIndex.
    'The ele\u0002\r\nments of a grid\u0002based map.',
  ]);

  // Use PdfPageIndex.disk(directory) on native platforms to store on disk.
  final pages = PdfPageIndex.memory();
  await for (final progress in pages.index(source, bookId: 'rules')) {
    print(
      '${progress.pagesRead}/${progress.pageCount} read, '
      '${progress.searchablePages} searchable, '
      'complete=${progress.complete}',
    );
  }

  final search = SearchIndex([pages.retriever]);
  for (final term in ['combat', 'elements', 'grid-based']) {
    final result = search.search(Query.parse(term));
    for (final hit in result.hits) {
      final text = pages.pageText(hit.group!, hit.page!)!['text'];
      print('$term -> ${hit.id} "$text" ${hit.matches}');
    }
  }
}
```

Output from running the snippet above.

```text
3/3 read, 2 searchable, complete=false
3/3 read, 2 searchable, complete=true
combat -> page:rules:1 "COMBAT Roll for initiative." {text: [(end: 6, start: 0)]}
elements -> page:rules:3 "The elements of a gridbased map." {text: [(end: 12, start: 4)]}
grid-based -> page:rules:3 "The elements of a gridbased map." {alt: [(end: 14, start: 10), (end: 20, start: 15)]}
```

See [example/searchlight_pdf_example.dart](example/searchlight_pdf_example.dart) for a runnable script that also maps each hit's ranges back to raw-text offsets.

## Providing page text (`PdfTextSource`)

`PdfTextSource` has two members.

- **`int get pageCount`.** Total pages in the PDF.
- **`Future<String> loadPageText(int pageNumber)`.** Returns the raw text of 1-based `pageNumber` (`1` through `pageCount`), or `''` for a page without text.

`PdfPageIndex.index` calls `loadPageText` one page at a time in ascending page order (skipping committed batches on resume) and never closes or disposes the source.
If Searchlight drops a damaged batch during a disk indexing run, `PdfPageIndex.disk` makes another pass that reads that batch's pages again, so a source must be able to return any page more than once.
Close or dispose the underlying PDF document yourself when you are done.

The following example wraps `pdfrx_engine` (in Flutter apps, import `package:pdfrx/pdfrx.dart` instead, where `PdfDocument` exposes the same API).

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

**Memory watch-out with PDFium (`pdfrx` / `pdfrx_engine`).**
An open `PdfDocument` retains parsed fonts and images until disposed, which can grow memory by hundreds of megabytes across a 500+ page book.
To cap memory while indexing, dispose and reopen the `PdfDocument` inside `loadPageText` every `PdfPageIndex.batchSize` (32) pages.

## Indexing and searching pages (`PdfPageIndex`)

`PdfPageIndex` indexes books one group per `bookId` with `'text'` and `'alt'` fields and exposes one search interface across disk and memory.

- **`PdfPageIndex.disk(String directory, {Tokenizer? tokenizer})`.** Stores pages in a Searchlight `DiskCollection` in `directory`. Native platforms only (`dart:io`, `dart:isolate`, `dart:ffi`); throws `UnsupportedError` on the web. Batch writes run on a short-lived worker isolate that keeps one `DiskCollection` open for the run, and this instance refreshes its own `DiskCollection` after each batch commit and on completion so its searches and progress see the new pages at once.
- **`PdfPageIndex.memory({Tokenizer? tokenizer})`.** Stores pages in an in-memory `Searchlight` database on all Dart platforms, including the web. Pages last as long as the `PdfPageIndex` instance. Writes run on the calling isolate.

When `tokenizer` is `null` (the default), both adapters use English with stemming and built-in stop words (`Tokenizer(stemming: true, useDefaultStopWords: true)`).
Indexing and search share that tokenizer.

### Interface and behavior

- **`PdfPageIndex.batchSize` (`32`).** Fixed number of pages read and committed per batch so a resumed run maps each committed batch to the same pages.
- **`index(PdfTextSource source, {required String bookId})`.** Calls `source.loadPageText` on the calling isolate in batches of `PdfPageIndex.batchSize` pages (so UI-isolate and platform-channel PDF engines work directly), normalizes each page with `normalizePdfPageText`, skips pages whose normalized `text` is empty, and commits each batch.
- **Live search and progress.** Each committed batch is searchable at once. `index` emits one `PdfIndexProgress` (`pagesRead`, `searchablePages`, `pageCount`, `complete`) with `complete == false` after each newly committed batch, then one with `complete == true` once finished (after `finishGroup` merges batch segments into one segment on disk). An already-complete `bookId` emits one `complete == true` event without calling `source.loadPageText`.
- **Resumable and crash-safe.** Cancelling the subscription stops after the current batch commits. Calling `index` again with the same `bookId` after cancellation, a source error, or a process crash skips committed batches and reaches the same final index. On disk, if a batch write detects a missing or damaged earlier batch, Searchlight drops it and `index` writes it again before finishing (up to 3 passes, then the stream fails with `StateError`).
- **`progress(String bookId, {required int pageCount})`.** Returns a `PdfIndexProgress` reporting how far `bookId` is indexed given its `pageCount`. `pagesRead` counts all pages in committed batches (or `pageCount` when complete), and `searchablePages` counts stored pages with text. Returns zeros and `complete == false` when `bookId` has no committed batches.
- **`bookIds`.** Returns the `Set<String>` of books that have at least one committed batch.
- **`needsRebuild`.** On disk, `true` when the directory was written in another format or with another tokenizer (opening empty), or when a missing or damaged segment file was dropped. Always `false` in memory.
- **`remove(String bookId)`.** Removes `bookId` and all of its pages. Does nothing when absent.
- **`refresh()`.** Rereads the disk manifest so another `PdfPageIndex.disk` instance on the same directory sees newly committed pages. Does nothing in memory.
- **`retriever`.** Returns a Searchlight `Retriever` (`Retriever.pages` on disk, `Retriever.records` in memory) for `SearchIndex`. Every hit has `id` `'page:<bookId>:<page>'`, `kind` `'page'`, `group` equal to `bookId`, 1-based `page`, and `matches` into `'text'` and `'alt'`.
- **`pageText(String bookId, int page)`.** Returns `{'text': ..., 'alt': ...}` for 1-based `page` of `bookId`, or `null` when the page is not indexed (blank page or absent book).
- **`pages(String bookId)`.** Returns the indexed page numbers of `bookId`, ascending; blank pages are absent.
- **`readPages(String bookId, Iterable<int> pages)`.** Returns the `text` of each indexed page in `pages`, keyed by page number. On disk it opens each of the book's files at most once per call, so prefer it to `pageText` when reading many pages (the 659 stored pages of a 663-page rulebook read in 3.5 ms in 32-page batches on an M4 Mac mini, against 11.1 ms through `pageText`).

The following example indexes a book on disk, checks `needsRebuild` and `progress`, removes a replaced book before re-indexing, refreshes an already-open reader, and searches pages alongside a `Searchlight` notes database in one `SearchIndex`.

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';

Future<void> indexAndSearchBook({
  required String indexDirectory,
  required PdfTextSource source,
  required String bookId,
  required bool pdfChanged,
}) async {
  // Run PdfPageIndex.disk reads and synchronous methods off the Flutter UI isolate.
  final reader = PdfPageIndex.disk(indexDirectory);
  final pages = PdfPageIndex.disk(indexDirectory);
  if (pages.needsRebuild) {
    // Ignore app-side "indexed" flags and re-index every book that is missing
    // from pages.bookIds or has complete == false in pages.progress(...).
  }
  if (pdfChanged) {
    // index() leaves a complete bookId untouched until you remove it.
    pages.remove(bookId);
  }

  final before = pages.progress(bookId, pageCount: source.pageCount);
  if (!before.complete) {
    await for (final progress in pages.index(source, bookId: bookId)) {
      print(
        'Read ${progress.pagesRead}/${progress.pageCount} '
        '(${progress.searchablePages} searchable, complete=${progress.complete})',
      );
    }
  }

  // A separate PdfPageIndex.disk instance sees writes after calling refresh().
  reader.refresh();

  final notes = Searchlight.create(
    tokenizer: Tokenizer(stemming: true, useDefaultStopWords: true),
    schema: Schema({
      'kind': const TypedField(SchemaType.enumType),
      'bookId': const TypedField(SchemaType.enumType),
      'page': const TypedField(SchemaType.number),
      'body': const TypedField(SchemaType.string),
    }),
  );
  notes.insert({
    'id': 'note:1',
    'kind': 'note',
    'bookId': bookId,
    'page': 1,
    'body': 'Magic rules summary.',
  });

  final search = SearchIndex([
    reader.retriever,
    Retriever.records(notes, group: 'bookId', kind: 'kind', page: 'page'),
  ]);

  final first = search.search(
    Query.parse('magic'),
    groups: {bookId},
    kinds: const {'page', 'note'},
    limit: 20,
  );
  print('Books indexed: ${reader.bookIds}, hits: ${first.total}');

  if (first.next case final cursor?) {
    final second = search.search(
      Query.parse('magic'),
      groups: {bookId},
      kinds: const {'page', 'note'},
      limit: 20,
      after: cursor,
    );
    print('Next page hits: ${second.hits.length}');
  }
}
```

### Operational notes

- **Replaced PDFs.** `index` leaves a complete `bookId` untouched. Track file fingerprints (size, modified time, or SHA-256) in your app and call `pages.remove(bookId)` before re-indexing a changed PDF.
- **Rebuilds (`needsRebuild`).** When `pages.needsRebuild` is `true` on disk, ignore app-side "already indexed" state and re-index every book that is absent from `pages.bookIds` or whose `pages.progress(bookId, pageCount: ...).complete` is `false`.
- **Custom `Tokenizer`.** Indexing and search share the index's `Tokenizer`, and Searchlight 0.4.0 re-parses `query.input` with each retriever's own tokenizer, so you do not need to repeat a custom tokenizer in `Query.parse`. `PdfPageIndex.disk` throws `ArgumentError` for a `Tokenizer` with a custom `stemmer`, `tokenizeSkipProperties`, or `stemmerSkipProperties`, because `DiskCollection` cannot record them in its manifest. `PdfPageIndex.memory` accepts any `Tokenizer`.
- **Stream errors.** Exceptions from `source.loadPageText` propagate to the stream while earlier batches remain committed. On disk, an uncaught worker isolate error arrives as `RemoteError`, and an unexpected worker exit arrives as `StateError`.
- **One run per `bookId`.** Run at most one `index` stream per `bookId` at a time. Concurrent runs on the same `bookId` race (on disk, once one finishes the group, the other's next batch write fails with a `RemoteError` wrapping Searchlight's `StateError`). Concurrent runs on different `bookId`s are safe on disk because `DiskCollection` serializes writes with a file lock.
- **UI-isolate reads on disk.** `PdfPageIndex.disk` offloads batch writes during `index`, while `PdfPageIndex.disk(...)`, `refresh`, `remove`, `pageText`, and `SearchIndex.search` over `pages.retriever` perform synchronous file I/O on the calling isolate. Keep a long-lived worker isolate for disk reads in Flutter apps so the UI does not block and segment dictionaries stay warm.

## Text normalization (`normalizePdfPageText`)

`normalizePdfPageText(String raw)` returns a `NormalizedPageText` containing two searchable strings (`text` and `alt`) plus UTF-16 offset maps back to `raw`.

- **Hyphenated splits (`U+0002` and `U+00AD`).** Between two letters (across optional whitespace or line breaks), PDFium's hyphen mark (`U+0002`) and soft hyphens (`U+00AD`) rejoin the word in `text` (`ele\u0002\r\nments` becomes `elements`; `grid\u0002based` becomes `gridbased`) and append its separated parts to `alt` (`ele ments`; `grid based`). A word split twice (`non\u0002player\u0002character`) joins into `nonplayercharacter` in `text` and records every split step in `alt` (`non player nonplayer character`). Outside letter-to-letter pairs, `U+0002` becomes a single space (`me\u00028` becomes `me 8`) and `U+00AD` is dropped (`4\u00AD2` becomes `42`).
- **Letter-spaced capitals.** Collapses runs of 4 or more single uppercase letters separated by single raw ASCII spaces (`C O M B A T` becomes `COMBAT`). Runs stop at line breaks, so headings on consecutive lines stay separate words. Shorter runs (`A B C`) and lowercase runs stay separated.
- **Ligatures and apostrophes.** Expands `ﬀ`, `ﬁ`, `ﬂ`, `ﬃ`, `ﬄ`, `ﬅ`, and `ﬆ` (`U+FB00` to `U+FB06`) into ASCII letters, and converts `‘` (`U+2018`), `’` (`U+2019`), and `ʼ` (`U+02BC`) to `'`.
- **Whitespace and control characters.** Collapses line breaks, tabs, Unicode and non-breaking spaces, and control characters into single ASCII spaces and trims both ends. Whitespace-only pages produce empty `text` and empty `alt`.

Plain ASCII hyphens (`-`) are left as written.
Searchlight's `Tokenizer` indexes inline `grid-based` as both `gridbased` and `grid` + `based`, while literal `-` characters before a newline are not rejoined.

**Index and search both `text` and `alt`.**
Rejoined words (`elements`) match `text`, while separated halves of wrapped compounds (`grid`, `based`, and `grid-based`, which `Query.parse` parses as the phrase `"grid based"`) match `alt`.
`PdfPageIndex` indexes and searches both fields automatically.
If you feed `normalizePdfPageText` into another backend such as SQLite FTS5, store and query both fields.

**Snippets for `alt`-only hits.**
When a query matches only `alt`, `hit.matches` has an `'alt'` entry and no `'text'` entry.
When rendering excerpts from `pages.pageText(bookId, page)`, check `'text'` first.
If you fall back to `'alt'`, remember that `alt` holds only space-separated split-word parts rather than full sentences.

### Mapping normalized ranges back to raw text

`NormalizedPageText` maps UTF-16 ranges in `text` or `alt` back to UTF-16 ranges in `raw`.

- **`rawRange(int start, int end)`.** Returns `({int start, int end})` in `raw` for `[start, end)` in `text` (an empty range `start == end` returns a zero-length raw range). Throws `RangeError` if out of bounds.
- **`altRawRanges(int start, int end)`.** Returns `List<({int start, int end})>`, one range per split word touched, in page order. Each range spans the whole split word (both halves and the break between them), even if `[start, end)` covers only one half. Throws `RangeError` if out of bounds.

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

## Highlighting matches (`matchBoxes` and `PageTextLines`)

Searchlight hits (`SearchIndexHit`, `DiskHit`, `SearchHit`) expose `hit.matches` as `Map<String, List<({int start, int end})>>` of UTF-16 ranges into the indexed `'text'` and `'alt'` fields.
`matchBoxes` converts those ranges into page highlight rectangles.

- **`PageRect(double left, double top, double right, double bottom)`.** Rectangle in unrotated PDF page coordinates (origin at bottom-left, y pointing up so `top >= bottom`, unit in points, matching PDFium and `pdfrx`'s `PdfRect`). The argument order is `(left, top, right, bottom)`.
- **`PageTextLines(String rawText, List<PageRect> charRects)`.** Pairs `rawText` code units and `charRects` 1-to-1 (up to the shorter length) and groups them into lines across explicit `\r`/`\n`, wrapped lines without line breaks, multi-column layouts, and sideways text such as rotated tables. Call `lines.boxes(int start, int end)` directly with raw-text UTF-16 offsets (clamped if out of bounds) to compute full-line boxes for saved highlights or annotations outside search.
- **`matchBoxes(NormalizedPageText page, PageTextLines lines, Map<String, List<({int start, int end})>> matches)`.** Reads `'text'` and `'alt'` ranges (ignoring other keys) and returns `List<List<PageRect>>` in page order. Each inner list holds one match, with one box per spanned line stretched across that line's full thickness.

Edge cases handled by `matchBoxes`.

- **Split words.** A match on a hyphen-split word (in `'text'` or on either half in `'alt'`) marks both halves across their lines. An `'alt'` match spanning two split words produces one inner list per word and marks nothing between them.
- **Overlaps.** A match contained inside an earlier match (such as an `'alt'` half inside a `'text'` match) is dropped. A partial overlap is marked only past the earlier match.
- **Stale indexes.** Ranges outside `page.text` or `page.alt` (for example, if the PDF changed after indexing) are skipped instead of throwing `RangeError`.
- **Rotated pages (`/Rotate`).** Boxes stay in unrotated PDF page coordinates (matching PDFium's `charRects`), so transform them with the page when painting (for example, `pdfrx`'s `PdfRect.toRectInDocument(page: pdfPage, pageRect: pageRect)`).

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

Each inner list represents one match in page order (so you can scroll to the first match or outline the active one).
Flatten the outer list to paint every match on the page.

## Upgrading from 0.1.x to 0.2.0

| 0.1.x | 0.2.0 | Notes |
| --- | --- | --- |
| `searchlight: ^0.3.0` | `searchlight: ^0.4.0` | Searchlight 0.4.0 passes text analysis to `Searchlight.create` via `tokenizer:`, filters `SearchIndex.search(query, {groups, kinds, limit, after})` without `SearchContext`, renames `hit.bookId` to `hit.group` and `countsByBook` to `countsByGroup`, and removes `Searchlight.dispose`. |
| `PdfBookIndexer(dir).index(source, bookId: id)` | `PdfPageIndex.disk(dir).index(source, bookId: id)` | `PdfBookIndexer` is removed. `index` stream events and `PdfIndexProgress` are unchanged. Replace `PdfBookIndexer.batchSize` with `PdfPageIndex.batchSize`. |
| Working out saved progress from `DiskGroup.batches` | `pages.progress(bookId, pageCount: pageCount)` | Use `pages.bookIds`, `pages.needsRebuild`, `pages.remove`, `pages.refresh`, `pages.pageText`, and `pages.retriever` instead of opening a separate `DiskCollection`. |
| `readPdfPages` and `PdfPageRecord` (including manual web schemas) | `PdfPageIndex.memory()` | `readPdfPages` and `PdfPageRecord` are removed. `PdfPageIndex.memory` skips blank pages, matches `.disk` tokenizer defaults, and works with `SearchIndex` through `pages.retriever` on every platform including web. |
| `PdfBookIndexer(dir, tokenizer: customStemmer)` | Built-in stemmer on disk, or `PdfPageIndex.memory(tokenizer: ...)` | `DiskCollection.open` in Searchlight 0.4.0 throws `ArgumentError` for a custom `stemmer` or skip properties. Delete any 0.1.x disk directory built with a custom stemmer and index again. |

If you used `readPdfPages` to feed an external backend such as SQLite FTS5, loop from `1` to `source.pageCount`, call `normalizePdfPageText(await source.loadPageText(page))`, and store `page.text` and `page.alt` in two indexed columns.

## Known limits and scope

### Known limits

- **Rotated pages (`/Rotate`) and line-break hyphens.** On pages with `/Rotate`, PDFium drops the end-of-line `U+0002` hyphen mark, so words split across lines there are not rejoined ([#4](https://github.com/Jason-Holt-Digital/searchlight_pdf/issues/4)). `matchBoxes` still works on rotated pages using unrotated page coordinates.
- **Caseless scripts.** Rejoining across `U+0002` and `U+00AD` needs letters with upper and lower case (Latin, Greek, Cyrillic, Armenian, and similar). In Hebrew, Arabic, CJK, and other caseless scripts the word is not rejoined. `U+0002` becomes a space and a line break stays a space, so the halves are separate words (`שלו\u0002\r\nם` becomes `שלו ם`). A soft hyphen (`U+00AD`) with no whitespace around it is removed (`שלו\u00ADם` becomes `שלום`).
- **Plain ASCII line-break hyphens.** Only `U+0002` and `U+00AD` trigger word rejoining. Engines emitting a literal ASCII `-` before a newline are not rejoined.
- **Letter-spaced collapsing.** Only runs of 4 or more single uppercase letters separated by single ASCII spaces collapse. Shorter runs and lowercase letter-spaced text stay separated.

### Out of scope

- **PDF parsing and text extraction.** Supplied by your PDF engine behind `PdfTextSource`.
- **OCR.** Scanned or image-only PDFs yield no text, and `PdfPageIndex` skips empty pages.
- **PDF rendering and highlight painting.** Handled by your viewer.
- **Indexing scheduler and staleness tracking.** Your app decides which books to index, when to pause, and when to remove or rebuild a book.

### Full example app

See [Searchlight's Flutter example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example) for an end-to-end Flutter integration searching PDFs on macOS and the web with `SearchIndex` and `matchBoxes` over `pdfrx`.

## License

Apache License 2.0. See [LICENSE](LICENSE).

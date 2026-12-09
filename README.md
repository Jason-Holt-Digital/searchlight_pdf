# Searchlight PDF

Turns PDF page text into [Searchlight](https://pub.dev/packages/searchlight)-ready
page records. Pure Dart: the app extracts text with the PDF engine it already
uses and passes it in through `PdfTextSource`.

## What it does

PDF engines return text with quirks that break word search. `normalizePdfPageText`
fixes the ones seen in real rulebooks:

- pdfium marks a word split across a line with U+0002 (`ele` U+0002 `ments`),
  and some PDFs use a soft hyphen (U+00AD). The word is rejoined (`elements`),
  and both parts go into `alt`, so `grid` still finds `grid-based`.
- Letter-spaced headings (`C O M B A T`) become one word (`COMBAT`).
- Ligatures (`ﬁ`, `ﬃ`) are expanded and curly apostrophes become `'`.
- Line breaks, tabs, non-breaking and other spaces, and control characters
  become single spaces.

The result keeps a map back to the raw text, so a match in the normalized text
can be mapped to the engine's character boxes for highlighting:

```dart
final page = normalizePdfPageText(rawText);
final at = page.text.indexOf('elements');
final raw = page.rawRange(at, at + 'elements'.length);
// raw.start and raw.end index the engine's text and character boxes.
```

## Indexing a book to disk

`PdfBookIndexer` writes a book into a Searchlight `DiskCollection`, 32 pages
per batch segment. Each batch is read from your `PdfTextSource`, then
normalized and written on a worker isolate. Every committed batch is
searchable at once, and the batches are merged when the book is done.

```dart
final indexer = PdfBookIndexer(indexDirectory);
await for (final progress in indexer.index(source, bookId: book.id)) {
  // searchablePages counts only pages with text; scans and blank pages
  // are not indexed.
  showProgress(progress.searchablePages, progress.pagesRead, progress.pageCount);
}

final collection = DiskCollection.open(indexDirectory);
final hits = collection.search(Query.parse('grid-based'));
```

A run that stops early (the subscription is cancelled, the source throws, or
the app is killed) resumes from its committed batches the next time you call
`index`. A complete book is left as it is. Which books to index, when, and
whether to remove a book or rebuild after `DiskCollection.needsRebuild` are
the app's decisions.

`tool/index_pdf.dart` indexes a real PDF through `pdfrx_engine` while it
searches the collection, and reports peak memory without PDFium:

```sh
dart build cli -t tool/index_pdf.dart -o build/index_pdf
PDFIUM_PATH=$PWD/build/index_pdf/bundle/lib/libpdfium_dart.dylib \
  build/index_pdf/bundle/bin/index_pdf --query magic book.pdf
```

## Marking matches on the page

`matchBoxes` turns a hit's match ranges into boxes on the page, one list per
match with one box per line it spans. Each box runs along the matched
characters and across the full height of their line. A match on a split word,
in `text` or on either part in `alt`, marks both halves; an `alt` match that
runs over two split words marks each of them and nothing between. Boxes are in
the page's unrotated coordinates, as pdfium reports character boxes, so on a
page with `/Rotate` they turn with the page when it is drawn.

```dart
final raw = (await pdfPage.loadText())!; // pdfrx
final page = normalizePdfPageText(raw.fullText);
final lines = PageTextLines(raw.fullText, [
  for (final r in raw.charRects) PageRect(r.left, r.top, r.right, r.bottom),
]);
for (final match in matchBoxes(page, lines, hit.matches)) {
  // Each PageRect is in PDF page coordinates, y up.
}
```

`PageTextLines.boxes` gives the same boxes for a raw-text range, such as a
saved highlight. `tool/match_boxes_check.dart` checks the boxes for real
search hits in a PDF:

```sh
dart build cli -t tool/match_boxes_check.dart -o build/match_boxes_check
PDFIUM_PATH=$PWD/build/match_boxes_check/bundle/lib/libpdfium_dart.dylib \
  build/match_boxes_check/bundle/bin/match_boxes_check book.pdf
```

## Reading pages one at a time

Implement `PdfTextSource` over your engine, then read pages one at a time.
Only one page's text is held at a time, so long books never sit in memory
whole.

```dart
final class PdfrxTextSource implements PdfTextSource {
  PdfrxTextSource(this.document);

  final PdfDocument document;

  @override
  int get pageCount => document.pages.length;

  @override
  Future<String> loadPageText(int pageNumber) async =>
      (await document.pages[pageNumber - 1].loadText())?.fullText ?? '';
}

final db = Searchlight.create(schema: PdfPageRecord.schema);
await for (final record in readPdfPages(source, documentId: 'rules')) {
  db.insert(record.toSearchlightRecord());
}
final hits = db.search(
  query: Query.parse('elements'),
  properties: const ['text', 'alt'],
);
```

`fromPage` resumes reading after an interruption. The records also work with
other indexes, such as SQLite FTS5: store `text` and `alt` in two columns.

## Not included

OCR (scanned PDFs have no text to extract), rendering, and viewer widgets.
Painting the match boxes belongs to the app.

On a page with `/Rotate`, pdfium drops the hyphen at the end of a line, so a
word split across lines there is not rejoined
([#4](https://github.com/Jason-Holt-Digital/searchlight_pdf/issues/4)).

## Background

- [`docs/research/package-spec.md`](docs/research/package-spec.md): package scope
- [`docs/research/library-evaluation.md`](docs/research/library-evaluation.md):
  why extraction stays outside the package
- [`docs/research/current-understanding.md`](docs/research/current-understanding.md)

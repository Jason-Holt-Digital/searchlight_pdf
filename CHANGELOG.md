# Changelog

All notable changes to this project will be documented in this file.

## [0.2.2] - 2026-12-11

### Added

- `PdfPageIndex.pages(bookId)` lists a book's indexed page numbers, and
  `readPages(bookId, pages)` returns many pages' `text` at once. The disk
  index opens each of the book's files at most once per call, where
  `pageText` opens one per page. Needs searchlight's
  `DiskCollection.readPages`, so the package now requires searchlight
  `^0.4.2`.

## [0.2.1] - 2026-12-09

### Changed

- Requires Dart `^3.14.0` (was `^3.11.4`).
- The `public_member_api_docs` lint keeps every public API element
  documented.

## [0.2.0] - 2026-12-09

### Added

- `PdfPageIndex`, the searchable text of PDF books, with two adapters.
  `PdfPageIndex.disk(directory)` stores pages in a `DiskCollection` and
  writes batches on a short-lived isolate; `PdfPageIndex.memory()` keeps
  them in a `Searchlight` database and works on the web. Both read pages in
  batches of `PdfPageIndex.batchSize` (32), skip pages without text, resume
  a stopped run from the committed batches, and report `progress(bookId,
  pageCount:)`. Search them through `retriever` in a `SearchIndex`; hits
  have the id `page:<bookId>:<page>`, kind `page` and the book as group.
  `pageText`, `bookIds`, `remove`, `refresh` and `needsRebuild` complete
  the interface. Indexing and search share one tokenizer.

### Removed

- **Breaking:** `PdfBookIndexer`, replaced by `PdfPageIndex.disk`. Its
  `index` stream and `PdfIndexProgress` are unchanged; `progress` replaces
  working out saved progress from `DiskGroup.batches`.
- **Breaking:** `PdfPageRecord` and `readPdfPages`, replaced by
  `PdfPageIndex.memory`.

### Changed

- **Breaking:** requires `searchlight` `^0.4.0`.
- The library imports `dart:isolate` only on platforms with `dart:io`, so
  it compiles for the web.
## [0.1.0] - 2026-12-09

First release on pub.dev. Requires `searchlight` `^0.3.0`.

### Added

- `PdfTextSource`: the interface an app implements over its PDF engine.
- `normalizePdfPageText`: rejoins words split by pdfium's hyphen mark
  (U+0002) or a soft hyphen (U+00AD) and keeps their parts in `alt`,
  collapses letter-spaced capitals, expands ligatures, straightens
  apostrophes, and collapses whitespace and control characters.
  `NormalizedPageText.rawRange` maps a range in `text` back to the raw
  text, and `NormalizedPageText.altRawRanges` maps a range in `alt` to the
  raw text of each whole split word it touches.
- `readPdfPages` and `PdfPageRecord`: page-at-a-time records with a
  Searchlight schema.
- `PdfBookIndexer`: indexes a book into a Searchlight `DiskCollection` in
  32-page batch segments on a worker isolate, reports progress that counts
  only pages with text, and resumes from the last committed batch. A batch
  Searchlight drops as damaged during a run is written again before the
  book is finished.
- `matchBoxes`, `PageTextLines` and `PageRect`: map a hit's ranges on
  `text` or `alt` to line boxes from the engine's character boxes, for
  lines across the page or set sideways. Boxes are in the page's unrotated
  coordinates, so on a page with `/Rotate` the caller turns them with the
  page.
- `tool/index_pdf.dart` and `tool/match_boxes_check.dart`: index a real
  PDF through `pdfrx_engine` and check the match boxes for real hits.

### Known limits

- On a page with `/Rotate`, pdfium drops the hyphen at the end of a line,
  so a word split across lines there is not rejoined (#4).
- Split words are rejoined only in scripts with upper and lower case; in
  Hebrew, Arabic, CJK and other caseless scripts the halves stay separate.

## [0.1.0-dev.1] - 2026-03-30

### Added

- Bootstrapped the docs-first `searchlight_pdf` companion repo.
- Added package scope, current research, implementation planning, and
  interoperability notes with `searchlight`, `searchlight_highlight`, and
  `searchlight_parsedoc`.


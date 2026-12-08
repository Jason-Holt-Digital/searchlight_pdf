# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Added

- `PdfBookIndexer`: indexes a book into a Searchlight `DiskCollection` in
  32-page batch segments on a worker isolate, reports progress that counts
  only pages with text, and resumes from the last committed batch.
- `tool/index_pdf.dart`: indexes a PDF through `pdfrx_engine` while
  searching it, and reports peak memory without PDFium.
- `matchBoxes`, `PageTextLines` and `PageRect`: map a hit's ranges on
  `text` or `alt` to line boxes from the engine's character boxes, for
  lines across the page or set sideways.
- `NormalizedPageText.altRawRanges`: maps a range in `alt` to the raw
  text of each whole split word it touches.
- `tool/match_boxes_check.dart`: checks the boxes for real hits in a PDF.

### Changed

- Depends on `searchlight` from its git repository until 0.3.0 is published,
  for `DiskCollection`.

## [0.1.0] - 2026-11-25

### Added

- `PdfTextSource`: the interface an app implements over its PDF engine.
- `normalizePdfPageText`: rejoins words split by pdfium's hyphen mark
  (U+0002) or a soft hyphen (U+00AD) and keeps their parts as extra terms, collapses letter-spaced capitals,
  expands ligatures, straightens apostrophes, and collapses whitespace and
  control characters. `NormalizedPageText.rawRange` maps normalized ranges back to
  the raw text.
- `readPdfPages` and `PdfPageRecord`: page-at-a-time records with a
  Searchlight schema.

## [0.1.0-dev.1] - 2026-03-30

### Added

- Bootstrapped the docs-first `searchlight_pdf` companion repo.
- Added package scope, current research, implementation planning, and
  interoperability notes with `searchlight`, `searchlight_highlight`, and
  `searchlight_parsedoc`.


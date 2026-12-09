/// Indexes and searches PDF page text with Searchlight.
///
/// Extraction stays behind [PdfTextSource], so this package is pure Dart and
/// works with any PDF engine the app already uses.
library;

export 'src/match_boxes.dart';
export 'src/page_index.dart' show PdfIndexProgress, PdfPageIndex;
export 'src/page_text.dart';
export 'src/text_source.dart';

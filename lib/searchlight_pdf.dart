/// Turns PDF page text into Searchlight-ready page records.
///
/// Extraction stays behind [PdfTextSource], so this package is pure Dart and
/// works with any PDF engine the app already uses.
library;

export 'src/indexer.dart';
export 'src/match_boxes.dart';
export 'src/page_record.dart';
export 'src/page_text.dart';
export 'src/text_source.dart';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/src/page_index.dart';

/// Throws: there is no file system on the web.
PdfPageIndex openDiskPageIndex(String directory, Tokenizer? tokenizer) =>
    throw UnsupportedError(
      'PdfPageIndex.disk needs dart:io; use PdfPageIndex.memory on the web',
    );
